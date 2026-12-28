import SwiftUI
import AppKit
import SiteDockCore
import ImageIO
import UniformTypeIdentifiers

enum Shelf: String, CaseIterable {
    case all = "全部项目"
    case running = "运行中"
    case favorites = "收藏"
    case rediscover = "很久没看"
    case archive = "已归档"
    var icon: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .running: return "play.circle"
        case .favorites: return "star"
        case .rediscover: return "clock.arrow.circlepath"
        case .archive: return "archivebox"
        }
    }
}
enum Panel: Identifiable {
    case preferences
    case edit(UUID)
    case trust(UUID, String)
    var id: String {
        switch self {
        case .preferences: return "preferences"
        case .edit(let id): return "edit" + id.uuidString
        case .trust(let id, _): return "trust" + id.uuidString
        }
    }
}
extension RunStatus {
    var active: Bool {
        switch self { case .running, .starting, .stopping: return true; default: return false }
    }
    var url: URL? {
        if case .running(let url) = self { return url }
        return nil
    }
    var message: String? {
        if case .failed(let message) = self { return message }
        return nil
    }
    var name: String {
        switch self {
        case .idle: return "未运行"
        case .starting: return "启动中"
        case .running: return "运行中"
        case .stopping: return "停止中"
        case .failed: return "启动异常"
        }
    }
}

private final class ScanTask: @unchecked Sendable {
    let flag = Progress(totalUnitCount: 1)
    var cancelled: Bool { flag.isCancelled }
    func cancel() { flag.cancel() }
}

@MainActor final class DockModel: ObservableObject {
    @Published var library: Library
    @Published var selection: UUID?
    @Published var shelf = Shelf.all
    @Published var query = ""
    @Published var statuses: [UUID: RunStatus] = [:]
    @Published var scanActive = false
    @Published var scanDetail = ""
    @Published var scanSummary = ""
    @Published var sidebarVisible = true
    @Published var logsVisible = false
    @Published var panel: Panel?
    @Published var notice: String?
    @Published var persistentError: String?
    @Published var logVersion = 0
    @Published var searchFocus = 0
    @Published var addressFocus = 0
    @Published var currentImage: NSImage?
    @Published var pausedSites = Set<UUID>()
    @Published var missingSites = Set<UUID>()
    @Published private(set) var browser = ChromePreview()
    private var backgroundTabs: [(UUID, ChromePreview)] = []
    private var appearance = (dark: false, reduceMotion: false)
    private var windowVisible = true
    let store: LocalStore
    let runner = ProjectRunner()
    weak var window: NSWindow?
    private var logs: [UUID: String] = [:]
    private var restarting = Set<UUID>()
    private var scanTask: ScanTask?
    private var shuttingDown = false
    private var canWrite = true
    private var noticeWork: DispatchWorkItem?
    private let photoQueue = DispatchQueue(label: "SiteDock.snapshots", qos: .utility)
    private var previewToken = UUID()
    private var lastURLs: [UUID: URL] = [:]
    private var shouldAutoSelect = true

    init(store: LocalStore = .init()) {
        self.store = store
        do { self.library = try store.load() }
        catch {
            if let recovered = try? store.recoverIfCorrupt() {
                self.library = recovered
                notice = "已从上次保存的备份恢复项目库，损坏的原文件已保留。"
            } else {
                self.library = Library()
                canWrite = false
                persistentError = "项目库无法读取，已暂停写入。原文件保留在 \(store.file.path)。"
            }
        }
        selection = library.lastSelection
        if selected?.archived == true { shelf = .archive }
        runner.onStatus = { [weak self] id, state in self?.update(id, state) }
        runner.onLog = { [weak self] id, message in self?.appendLog(id, message) }
        wire(browser)
        if selection == nil || selected == nil || !(selected.map(library.inScope) ?? false) {
            selection = displayed.first?.id
        }
        readSnapshot()
    }

    private func wire(_ tab: ChromePreview) {
        tab.onNotice = { [weak self, weak tab] text in
            guard let self, self.browser === tab else { return }
            self.showNotice(text)
        }
        tab.onExternal = { [weak self, weak tab] url in
            guard let self, self.browser === tab, self.windowVisible else { return }
            self.confirmExternal(url)
        }
        tab.onFile = { [weak self, weak tab] multiple, handler in
            guard let self, self.browser === tab, self.windowVisible else { handler([]); return }
            self.chooseFiles(multiple, completion: handler)
        }
        tab.onDialog = { [weak self, weak tab] info, handler in
            guard let self, self.browser === tab, self.windowVisible else { handler(false, nil); return }
            self.javascriptDialog(info, handler: handler)
        }
        tab.onPageReady = { [weak self] id, value in
            if let url = URL(string: value), LocalSite.allows(url) { self?.lastURLs[id] = url }
        }
        tab.setAppearance(dark: appearance.dark, reduceMotion: appearance.reduceMotion)
    }

    func setBrowserAppearance(dark: Bool, reduceMotion: Bool) {
        appearance = (dark, reduceMotion)
        browser.setAppearance(dark: dark, reduceMotion: reduceMotion)
        for (_, tab) in backgroundTabs { tab.setAppearance(dark: dark, reduceMotion: reduceMotion) }
    }

    func setWindowVisible(_ visible: Bool) {
        windowVisible = visible
        guard browser.projectID != nil else { return }
        if visible { browser.resumeStream() } else { browser.pauseStream() }
    }

    func load() {
        if library.scanOnOpen || library.lastScan == nil { scan() }
        else { checkPaths() }
    }

    var selected: Site? { selection.flatMap(site) }
    func site(_ id: UUID) -> Site? { library.sites.first { $0.id == id } }
    func status(_ id: UUID) -> RunStatus { statuses[id] ?? .idle }
    var activeCount: Int { statuses.values.filter(\.active).count }
    var scoped: [Site] { library.sites.filter { library.inScope($0) || status($0.id).active } }
    func inShelf(_ site: Site, _ category: Shelf) -> Bool {
        if category == .archive { return site.archived }
        guard !site.archived else { return false }
        switch category {
        case .all: return true
        case .running: return status(site.id).active
        case .favorites: return site.favorite
        case .rediscover:
            return !status(site.id).active && (site.lastOpened.map { Date().timeIntervalSince($0) >= 14 * 86400 } ?? true)
        case .archive: return false
        }
    }
    func count(_ category: Shelf) -> Int { scoped.filter { inShelf($0, category) }.count }
    var displayed: [Site] {
        let filtered = scoped.filter { inShelf($0, shelf) && $0.matches(query) }
        return filtered.sorted { a, b in
            if a.favorite != b.favorite && shelf != .rediscover { return a.favorite }
            if shelf == .rediscover {
                let earlier = a.lastOpened ?? .distantPast, later = b.lastOpened ?? .distantPast
                if earlier != later { return earlier < later }
                if a.lastActivity != b.lastActivity { return a.lastActivity < b.lastActivity }
            } else if !library.sortByName, a.lastActivity != b.lastActivity { return a.lastActivity > b.lastActivity }
            let order = a.shortName.localizedStandardCompare(b.shortName)
            return order == .orderedSame ? a.path < b.path : order == .orderedAscending
        }
    }
    func rowTitle(_ site: Site) -> String {
        let conflict = library.sites.contains { $0.id != site.id && $0.shortName == site.shortName && $0.title != site.title }
        return conflict && site.name.isEmpty ? site.title : site.shortName
    }
    var selectedLog: String { selection.flatMap { logs[$0] } ?? "" }
    func clearLog() {
        guard let selection else { return }
        logs[selection] = ""
        logVersion += 1
    }
    private func appendLog(_ id: UUID, _ text: String) {
        var value = logs[id] ?? ""
        value += text
        if value.utf8.count > 125_000 { value = "… 已省略较早的输出\n" + String(value.suffix(62_000)) }
        logs[id] = value
        if selection == id, logsVisible { logVersion += 1 }
    }
    func showNotice(_ text: String) {
        noticeWork?.cancel()
        notice = text
        let task = DispatchWorkItem { [weak self] in self?.notice = nil }
        noticeWork = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.3, execute: task)
    }
    func save() {
        guard canWrite else { return }
        do { try store.save(library); persistentError = nil }
        catch { persistentError = "项目库保存失败。\(error.localizedDescription)" }
    }
    private func mutate(_ id: UUID, _ change: (inout Site) -> Void) {
        guard let index = library.sites.firstIndex(where: { $0.id == id }) else { return }
        change(&library.sites[index])
    }

    func scan() {
        guard !shuttingDown else { return }
        scanTask?.cancel()
        let task = ScanTask()
        scanTask = task
        let roots = library.roots, excluded = library.excluded
        scanActive = true
        scanDetail = "正在查找项目…"
        let isFirst = library.lastScan == nil
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let report = ProjectScanner().scan(roots: roots, excluding: excluded, isCancelled: { task.cancelled }) { visited, count in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.scanTask === task else { return }
                    self.scanDetail = "已检查 \(visited) 个目录，发现 \(count) 个项目"
                }
            }
            DispatchQueue.main.async {
                guard let self, !task.cancelled, self.scanTask === task else { return }
                self.scanActive = false
                self.scanTask = nil
                let newCount = self.library.merge(report.projects)
                let paths = Set(report.projects.map(\.path))
                if !report.limited {
                    self.pausedSites = Set(self.scoped.filter { !$0.manual && !paths.contains($0.path) }.map(\.id))
                }
                self.checkPaths()
                var description = "扫描了 \(report.visited) 个目录，识别 \(report.projects.count) 个项目"
                if newCount > 0 && !isFirst { description += "，新增 \(newCount) 个" }
                if report.unreadable > 0 { description += "，跳过 \(report.unreadable) 个无法读取的目录" }
                if report.limited { description += "。已达到扫描上限，可单独添加更深的目录。" }
                self.scanSummary = description
                if self.selection == nil && self.shouldAutoSelect || self.selected.map({ !self.library.inScope($0) && !self.status($0.id).active }) == true {
                    self.select(self.displayed.first?.id)
                }
                self.save()
                if !isFirst || report.projects.isEmpty { self.showNotice(description) }
            }
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
        scanActive = false
        showNotice("已取消扫描，保留现有项目。")
    }

    private func checkPaths() {
        let records = scoped
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let missing = Set(records.filter { !FileManager.default.fileExists(atPath: $0.path) }.map(\.id))
            DispatchQueue.main.async { self?.missingSites = missing }
        }
    }

    func chooseShelf(_ category: Shelf) {
        shelf = category
        query = ""
        if !displayed.contains(where: { $0.id == selection }) { select(displayed.first?.id) }
        shouldAutoSelect = true
    }
    func moveSelection(_ step: Int) {
        let list = displayed
        guard !list.isEmpty else { return }
        let old = list.firstIndex { $0.id == selection } ?? (step > 0 ? -1 : list.count)
        select(list[min(list.count-1, max(0, old + step))].id)
    }
    func select(_ id: UUID?) {
        guard selection != id else { return }
        endPreview(keepAlive: true)
        selection = id
        shouldAutoSelect = id != nil
        library.lastSelection = id
        logsVisible = false
        notice = nil
        readSnapshot()
        if let id, let url = status(id).url { connect(id, url: url) }
        save()
    }
    func toggleFavorite(_ site: Site) {
        mutate(site.id) { $0.favorite.toggle() }
        if shelf == .favorites, site.favorite, selection == site.id { select(displayed.first?.id) }
        save()
    }
    func archive(_ site: Site) {
        guard !status(site.id).active else { showNotice("请先停止项目，再归档。"); return }
        mutate(site.id) { $0.archived.toggle() }
        if selection == site.id { select(displayed.first?.id) }
        save()
        showNotice(site.archived ? "已恢复到全部项目。" : "已归档，项目文件保留在原处。")
    }
    func edit(_ site: Site) { panel = .edit(site.id) }
    func saveEdits(_ edit: Site) {
        mutate(edit.id) { site in
            site.name = edit.name.trimmingCharacters(in: .whitespacesAndNewlines)
            site.note = edit.note.trimmingCharacters(in: .whitespacesAndNewlines)
            site.tags = edit.tags
            if site.settings != edit.settings || site.path != edit.path { site.trustedFingerprint = nil }
            site.settings = edit.settings
            if site.path != edit.path { site.detection = edit.detection; site.manual = true }
        }
        if !status(edit.id).active { statuses[edit.id] = .idle }
        checkPaths()
        panel = nil
        save()
        showNotice("已保存项目设置。")
    }
    func configure(_ newLibrary: Library) {
        let rescan = newLibrary.roots != library.roots || newLibrary.excluded != library.excluded
        let reconnect = newLibrary.chromePath != library.chromePath
        library.roots = newLibrary.roots
        library.excluded = newLibrary.excluded
        library.chromePath = newLibrary.chromePath
        library.keepSnapshots = newLibrary.keepSnapshots
        library.scanOnOpen = newLibrary.scanOnOpen
        library.sortByName = newLibrary.sortByName
        panel = nil
        save()
        if rescan { scan() }
        if reconnect {
            closeBackgroundTabs()
            reconnectPreview()
        }
    }
    func addFolder(_ url: URL) {
        let location = url.resolvingSymlinksInPath().path
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: location, isDirectory: &isDirectory), isDirectory.boolValue else {
            showNotice("请选择一个项目文件夹。"); return
        }
        let item = ProjectScanner().detect(at: location)
        let newSite = item ?? Detection(path: location, title: url.lastPathComponent, framework: "自定义", command: "",
                                        reason: "还未识别启动入口，请填写前台启动命令或选择静态网页。")
        let id: UUID
        if let existing = library.sites.first(where: { $0.path == newSite.path }) {
            id = existing.id
            mutate(id) { $0.manual = true; $0.archived = false; if let item { $0.detection = item } }
        } else {
            let added = Site(newSite, manual: true)
            library.sites.append(added)
            id = added.id
        }
        query = ""; shelf = .all
        pausedSites.remove(id); missingSites.remove(id)
        select(id)
        save()
        if item == nil { panel = .edit(id) }
        else { showNotice("项目已加入目录。") }
    }
    func chooseProject() {
        folderPanel("添加项目", multiple: false) { [weak self] urls in
            if let url = urls.first { self?.addFolder(url) }
        }
    }

    func toggle(_ site: Site) {
        if status(site.id).active { stop(site.id) }
        else { start(site) }
    }
    func start(_ site: Site) {
        guard !shuttingDown, !site.archived, !status(site.id).active else { return }
        if selection != site.id { select(site.id) }
        if !FileManager.default.fileExists(atPath: site.path) {
            missingSites.insert(site.id)
            showNotice("项目文件夹已移动，请重新指定位置。"); edit(site); return
        }
        missingSites.remove(site.id)
        if site.launch.validationMessage != nil { edit(site); return }
        if !site.launch.isStatic || site.launch.backend != nil {
            let signature = site.launchFingerprint()
            if site.trustedFingerprint != signature { panel = .trust(site.id, signature); return }
        }
        launch(site)
    }
    func confirmTrust(_ id: UUID, fingerprint: String) {
        panel = nil
        guard let site = self.site(id) else { return }
        guard site.launchFingerprint() == fingerprint else {
            showNotice("启动文件刚刚发生变化，请重新查看命令。"); return
        }
        mutate(id) { $0.trustedFingerprint = fingerprint }
        save()
        launch(site)
    }
    func clearTrust(_ id: UUID) {
        mutate(id) { $0.trustedFingerprint = nil }
        save()
    }
    private func launch(_ site: Site) {
        guard !shuttingDown, !status(site.id).active else { return }
        logs[site.id] = ""
        if site.launch.backend != nil { appendLog(site.id, "先启动后端，等待 HTTP 服务就绪。\n") }
        else { appendLog(site.id, site.launch.isStatic ? "启动内置静态服务\n" : "正在运行项目命令\n") }
        runner.start(site.request)
    }
    func useAutomaticPort(_ site: Site) {
        guard !status(site.id).active else { return }
        var settings = site.launch
        settings.port = nil
        mutate(site.id) { $0.settings = settings; $0.trustedFingerprint = nil }
        save()
        if let updated = self.site(site.id) { start(updated) }
    }
    func restart(_ site: Site) {
        if status(site.id).active {
            restarting.insert(site.id)
            runner.stop(site.id)
        } else { start(site) }
    }
    func stop(_ id: UUID) {
        restarting.remove(id)
        runner.stop(id)
    }
    func stopAll() {
        restarting.removeAll()
        runner.stopAll { [weak self] in self?.showNotice("已停止本次启动的所有项目。") }
    }
    func quit(_ callback: @escaping () -> Void) {
        shuttingDown = true
        scanTask?.cancel()
        restarting.removeAll()
        endPreview()
        closeBackgroundTabs()
        save()
        runner.stopAll { [weak self] in
            guard let self else { callback(); return }
            self.photoQueue.async { DispatchQueue.main.async { callback() } }
        }
    }
    private func update(_ id: UUID, _ state: RunStatus) {
        statuses[id] = state
        switch state {
        case .running(let url):
            mutate(id) { $0.lastOpened = Date(); $0.launches += 1 }
            save()
            lastURLs[id] = url
            if selection == id, !shuttingDown {
                if shelf == .rediscover { shelf = .all }
                connect(id, url: url)
            }
        case .stopping:
            if selection == id { endPreview(); save() }
            closeBackgroundTabs(id: id)
        case .idle, .failed:
            closeBackgroundTabs(id: id)
            if selection == id {
                if browser.projectID == id { endPreview(); save() }
                if shelf == .running { shelf = .all }
            }
            if restarting.remove(id) != nil, let item = site(id), !shuttingDown { start(item) }
        case .starting: break
        }
    }
    private func connect(_ id: UUID, url: URL) {
        guard !shuttingDown, selection == id else { return }
        if let index = backgroundTabs.firstIndex(where: { $0.0 == id }) {
            let tab = backgroundTabs.remove(at: index).1
            if tab.error == nil, tab.currentSite?.port == url.port {
                browser = tab
                if windowVisible { browser.resumeStream() }
                return
            }
            tab.close()
        }
        // At most two independent Chrome instances. Keep one most-recent
        // background page warm; the rest restore from their on-disk profiles.
        while backgroundTabs.count > 1 { backgroundTabs.removeFirst().1.close() }
        let previous = lastURLs[id]
        let openURL = previous.flatMap { LocalSite.allows($0, port: url.port) ? $0 : nil } ?? url
        browser.open(project: id, url: openURL, profiles: store.profiles, chromePath: library.chromePath)
        if !windowVisible { browser.pauseStream() }
    }
    private func closeBackgroundTabs(id: UUID? = nil) {
        for (key, tab) in backgroundTabs where id == nil || key == id { tab.close() }
        backgroundTabs.removeAll { id == nil || $0.0 == id }
    }
    private func endPreview(keepAlive: Bool = false) {
        if let id = browser.projectID, let frame = browser.latestImage, browser.error == nil {
            if let url = URL(string: browser.address), LocalSite.allows(url) { lastURLs[id] = url }
            if library.keepSnapshots { writeSnapshot(id, frame: frame) }
        }
        if keepAlive, let id = browser.projectID, status(id).url != nil, browser.error == nil {
            browser.pauseStream()
            backgroundTabs.append((id, browser))
            browser = ChromePreview()
            wire(browser)
        } else {
            browser.close()
        }
    }
    func reconnectPreview() {
        guard let id = selection, let url = status(id).url else { return }
        endPreview()
        connect(id, url: url)
    }
    func savePreview() {
        guard let id = browser.projectID, let frame = browser.latestImage else { return }
        writeSnapshot(id, frame: frame)
        save()
        showNotice("已将当前画面保存到本机。")
    }
    private func writeSnapshot(_ id: UUID, frame: CGImage) {
        let store = store
        let date = Date()
        mutate(id) { $0.snapshotDate = date }
        if selection == id { currentImage = NSImage(cgImage: frame, size: .zero) }
        photoQueue.async { [weak self] in
            do {
                try FileManager.default.createDirectory(at: store.pictures, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                let buffer = NSMutableData()
                guard let target = CGImageDestinationCreateWithData(buffer, UTType.jpeg.identifier as CFString, 1, nil)
                else { throw CocoaError(.fileWriteUnknown) }
                CGImageDestinationAddImage(target, frame, [kCGImageDestinationLossyCompressionQuality: 0.87,
                                                          kCGImageDestinationImageMaxPixelSize: 1640] as CFDictionary)
                guard CGImageDestinationFinalize(target) else { throw CocoaError(.fileWriteUnknown) }
                try (buffer as Data).write(to: store.picture(id), options: .atomic)
            } catch {
                DispatchQueue.main.async {
                    self?.showNotice("未能写入预览图。\(error.localizedDescription)")
                    self?.mutate(id) { if $0.snapshotDate == date { $0.snapshotDate = nil } }
                    self?.save()
                }
            }
        }
    }
    private func readSnapshot() {
        currentImage = nil
        let token = UUID()
        previewToken = token
        guard let site = selected, site.snapshotDate != nil else { return }
        let file = store.picture(site.id)
        photoQueue.async { [weak self] in
            guard let data = try? Data(contentsOf: file) else { return }
            DispatchQueue.main.async {
                guard let self, self.previewToken == token, self.selection == site.id else { return }
                self.currentImage = NSImage(data: data)
            }
        }
    }
    func removeSnapshot(_ id: UUID) {
        if selection == id { currentImage = nil; previewToken = UUID() }
        let file = store.picture(id)
        photoQueue.async { try? FileManager.default.removeItem(at: file) }
        mutate(id) { $0.snapshotDate = nil }
        save()
    }
}
