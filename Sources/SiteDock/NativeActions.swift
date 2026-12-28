import AppKit
import UniformTypeIdentifiers
import SiteDockCore

@MainActor extension DockModel {
    func folderPanel(_ prompt: String, multiple: Bool, completion: @escaping ([URL]) -> Void) {
        let picker = NSOpenPanel()
        picker.title = prompt
        picker.prompt = prompt
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.canCreateDirectories = false
        picker.allowsMultipleSelection = multiple
        picker.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        guard let host = NSApp.keyWindow ?? window else { return }
        picker.beginSheetModal(for: host) { response in
            if response == .OK { completion(picker.urls) }
        }
    }
    func chooseChrome(_ completion: @escaping (String) -> Void) {
        let picker = NSOpenPanel()
        picker.prompt = "选择 Chrome"
        picker.allowedContentTypes = [.applicationBundle]
        picker.directoryURL = URL(fileURLWithPath: "/Applications")
        guard let host = NSApp.keyWindow ?? window else { return }
        picker.beginSheetModal(for: host) { response in
            if response == .OK, let url = picker.url { completion(url.path) }
        }
    }
    func chooseFiles(_ multiple: Bool, completion: @escaping ([String]) -> Void) {
        guard let window, window.attachedSheet == nil else { completion([]); return }
        let picker = NSOpenPanel()
        picker.title = "选择要提供给 \(selected?.shortName ?? "网站") 的文件"
        picker.prompt = "提供给网页"
        picker.allowsMultipleSelection = multiple
        picker.beginSheetModal(for: window) { response in completion(response == .OK ? picker.urls.map(\.path) : []) }
    }
    func javascriptDialog(_ info: ChromeDialog, handler: @escaping (Bool, String?) -> Void) {
        guard let window, window.attachedSheet == nil else { handler(false, nil); return }
        let alert = NSAlert()
        alert.messageText = "来自网页「\(selected?.shortName ?? "本地项目")」"
        alert.informativeText = info.text
        alert.addButton(withTitle: info.type == "alert" ? "关闭提示" : "确认")
        if info.type != "alert" { alert.addButton(withTitle: "取消") }
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 26))
        if info.type == "prompt" {
            input.stringValue = info.defaultValue
            alert.accessoryView = input
            alert.window.initialFirstResponder = input
        }
        alert.beginSheetModal(for: window) { response in
            handler(response == .alertFirstButtonReturn, info.type == "prompt" ? input.stringValue : nil)
        }
    }
    func confirmExternal(_ url: URL) {
        guard let window, window.attachedSheet == nil,
              let host = url.host, !host.isEmpty, ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { return }
        let alert = NSAlert()
        alert.messageText = "用外部 Chrome 打开 \(host)？"
        alert.informativeText = "「\(selected?.shortName ?? "项目")」要访问这个项目以外的页面。\n\n\(url.absoluteString.prefix(600))"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "在 Chrome 中打开")
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertSecondButtonReturn { self?.openChrome(url) }
        }
    }
    func openChrome(_ url: URL) {
        guard ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              let executable = ChromeLocation.executable(library.chromePath) else {
            showNotice(ChromeFailure.unavailable.localizedDescription); return
        }
        let app = URL(fileURLWithPath: executable).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
            if let error { DispatchQueue.main.async { self?.showNotice(error.localizedDescription) } }
        }
    }
    var visibleURL: URL? {
        guard let id = selection, let base = status(id).url else { return nil }
        if let shown = URL(string: browser.address), LocalSite.allows(shown, port: base.port) { return shown }
        return base
    }
    func reveal(_ site: Site) {
        let url = URL(fileURLWithPath: site.path, isDirectory: true)
        guard FileManager.default.fileExists(atPath: site.path) else { showNotice("没有找到原文件夹，请在项目设置中重新指定。"); return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
    func copy(_ text: String, message: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showNotice(message)
    }
    func editorURL() -> URL? {
        ["com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "com.apple.dt.Xcode"].compactMap {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
        }.first
    }
    func openFolder(_ site: Site, with application: URL) {
        let folder = URL(fileURLWithPath: site.path, isDirectory: true)
        guard FileManager.default.fileExists(atPath: site.path) else { showNotice("找不到项目文件夹。"); return }
        NSWorkspace.shared.open([folder], withApplicationAt: application, configuration: .init()) { [weak self] _, error in
            if let error { DispatchQueue.main.async { self?.showNotice(error.localizedDescription) } }
        }
    }
}

@MainActor extension DockModel {
    func eraseProfile(_ id: UUID) {
        guard site(id) != nil, !status(id).active, browser.projectID != id else { return }
        let profile = store.profiles.appendingPathComponent(id.uuidString, isDirectory: true)
        DispatchQueue.global(qos: .utility).async {
            let fm = FileManager.default
            do {
                if fm.fileExists(atPath: profile.path) {
                    let marker = profile.appendingPathComponent("SingletonLock").path
                    guard (try? fm.destinationOfSymbolicLink(atPath: marker)) == nil else {
                        throw CocoaError(.fileWriteFileExists)
                    }
                    try fm.removeItem(at: profile)
                }
                DispatchQueue.main.async { self.showNotice("此项目的 Chrome 浏览数据已清除。") }
            } catch {
                DispatchQueue.main.async { self.showNotice("未能移除浏览数据，请等待 Chrome 完全关闭后重试。") }
            }
        }
    }
}
