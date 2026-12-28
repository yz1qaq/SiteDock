import Foundation
import CryptoKit

public struct LaunchSettings: Codable, Equatable, Sendable {
    public var isStatic: Bool
    public var command: String
    public var port: Int?
    public var entryPath: String
    public var backend: Backend?

    public init(isStatic: Bool, command: String, port: Int?, entryPath: String = "/", backend: Backend? = nil) {
        self.backend = backend
        self.isStatic = isStatic
        self.command = command
        self.port = port
        self.entryPath = entryPath
    }

    public var validationMessage: String? {
        if let backend {
            if backend.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
               backend.command.contains("\0") || backend.command.utf8.count > 4096 { return "请填写有效的后端启动命令。" }
            if !(1...65535).contains(backend.port) { return "请填写代理所需的后端端口。" }
            if port == backend.port { return "网页和后端需要使用不同端口。" }
        }
        if !isStatic && command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "请输入前台启动命令。" }
        if !isStatic && (command.utf8.count > 4096 || command.contains("\0")) { return "请使用 4096 字节以内的有效命令。" }
        if let port, !(1...65535).contains(port) { return "端口应为 1 到 65535 之间的整数。" }
        guard entryPath.hasPrefix("/"), !entryPath.hasPrefix("//"), !entryPath.contains("\\"),
              !entryPath.contains("\n"), !entryPath.contains("\r"), entryPath.utf8.count <= 4096 else { return "请填写以 / 开头的本地页面路径。" }
        return nil
    }
}

public struct Site: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var detection: Detection
    public var name: String
    public var note: String
    public var tags: [String]
    public var favorite: Bool
    public var archived: Bool
    public var manual: Bool
    public var created: Date
    public var lastOpened: Date?
    public var snapshotDate: Date?
    public var launches: Int
    public var settings: LaunchSettings?
    public var trustedFingerprint: String?
    public var path: String { detection.path }
    public var folder: String { URL(fileURLWithPath: path).lastPathComponent }
    public var abbreviatedPath: String { (path as NSString).abbreviatingWithTildeInPath }
    public var title: String { !name.isEmpty ? name : (detection.title.isEmpty ? folder : detection.title) }
    public var shortName: String {
        if !name.isEmpty { return name }
        if title.hasPrefix("系统状态 · ") { return String(title.dropFirst("系统状态 · ".count)) }
        for token in [" · ", " | ", " - ", "｜", " — "] {
            if let first = title.components(separatedBy: token).first, !first.isEmpty, first != title { return first }
        }
        return title
    }
    public var subtitle: String {
        if !note.isEmpty { return note }
        if shortName != title && title.hasPrefix(shortName) {
            return String(title.dropFirst(shortName.count)).trimmingCharacters(in: CharacterSet(charactersIn: " ·|-｜—"))
        }
        return ""
    }
    public var lastActivity: Date { lastOpened ?? detection.modified ?? created }
    public var inferred: LaunchSettings {
        .init(isStatic: detection.isStatic, command: detection.command, port: detection.port, entryPath: detection.entryPath)
    }
    public var launch: LaunchSettings { settings ?? inferred }
    public var request: LaunchRequest {
        .init(id: id, path: path, command: launch.command, port: launch.port,
              isStatic: launch.isStatic, entryPath: launch.entryPath, backend: launch.backend)
    }
    public init(_ detection: Detection, manual: Bool = false) {
        id = UUID()
        self.detection = detection
        self.manual = manual
        self.name = ""
        note = ""
        tags = []
        favorite = false
        archived = false
        created = Date()
        launches = 0
    }

    public func matches(_ query: String) -> Bool {
        if query.isEmpty { return true }
        let haystack = [title, detection.title, abbreviatedPath, note, tags.joined(separator: " "), detection.framework,
                        launch.port.map(String.init) ?? "", launch.backend.map { String($0.port) } ?? ""].joined(separator: "\n")
        return query.split(whereSeparator: { $0.isWhitespace }).allSatisfy { haystack.localizedStandardContains($0) }
    }

    /// Remembers consent for a project and launch recipe, not a guarantee about every file
    /// it could execute. Editing a launch manifest, changing command or replacing a folder
    /// invalidates the reminder. Source files and secrets are not copied into the library.
    public func launchFingerprint() -> String {
        var digest = SHA256()
        func add(_ value: String) { digest.update(data: Data((value + "\0").utf8)) }
        add("SiteDock.launch.v1")
        add(URL(fileURLWithPath: path).resolvingSymlinksInPath().path)
        add(launch.command)
        add(launch.backend?.command ?? "")
        add(launch.backend.map { String($0.port) } ?? "")
        add(launch.port.map(String.init) ?? "auto")
        for name in ["", "Makefile", "makefile", "package.json", "pyproject.toml", "scripts/manage.mjs", "Procfile", "server.py", "serve.py",
                     "app.py", "main.py", "manage.py", "server.js", "server.mjs", "app.js", "index.js", "main.go",
                     "cmd/server/main.go", "cmd/web/main.go", "run.py", "streamlit_app.py", "index.php",
                     "server/main.ts", "server/main.js", "server/index.ts", "server/index.js", "server.ts",
                     "index.ts", "app.ts", "vite.config.ts", "vite.config.js", "vite.config.mjs"] {
            let item = name.isEmpty ? path : (path as NSString).appendingPathComponent(name)
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: item) else { continue }
            add(name)
            add(String(describing: attrs[.systemFileNumber]))
            if !name.isEmpty {
                add(String(describing: attrs[.modificationDate]))
                if attrs[.type] as? FileAttributeType == .typeRegular,
                   (attrs[.size] as? NSNumber)?.intValue ?? Int.max <= 2_000_000,
                   let data = FileManager.default.contents(atPath: item) { digest.update(data: data) }
            }
        }
        return Data(digest.finalize()).base64EncodedString()
    }
}

public struct Library: Codable, Equatable, Sendable {
    public var version = 1
    public var roots: [String]
    public var excluded: [String] = []
    public var sites: [Site] = []
    public var lastSelection: UUID?
    public var lastScan: Date?
    public var chromePath = ""
    public var keepSnapshots = true
    public var scanOnOpen = true
    public var sortByName = false
    public init(roots: [String] = [NSHomeDirectory()]) {
        self.roots = roots
    }
    public func inScope(_ site: Site) -> Bool {
        if site.manual { return true }
        return roots.contains { ProjectScanner.includes(path: site.path, from: $0) } &&
            !excluded.contains { site.path == $0 || site.path.hasPrefix($0 == "/" ? "/" : $0 + "/") }
    }
    @discardableResult
    public mutating func merge(_ detections: [Detection], now: Date = Date()) -> Int {
        var indices: [String: Int] = [:]
        for i in sites.indices { indices[sites[i].path] = i }
        let count = sites.count
        for detection in detections {
            if let i = indices[detection.path] {
                sites[i].detection = detection
            } else {
                indices[detection.path] = sites.count
                sites.append(Site(detection))
            }
        }
        lastScan = now
        return sites.count - count
    }
}

public struct LocalStore: Sendable {
    public var base: URL
    public init(base: URL? = nil) {
        self.base = base ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SiteDock", isDirectory: true)
    }
    public var file: URL { base.appendingPathComponent("library.json") }
    public var backup: URL { base.appendingPathComponent("library.previous.json") }
    public var profiles: URL { base.appendingPathComponent("Chrome", isDirectory: true) }
    public var pictures: URL { base.appendingPathComponent("Snapshots", isDirectory: true) }
    public func picture(_ id: UUID) -> URL { pictures.appendingPathComponent(id.uuidString).appendingPathExtension("jpg") }
    public func load() throws -> Library {
        guard FileManager.default.fileExists(atPath: file.path) else { return Library() }
        return try decode(file)
    }

    private func decode(_ source: URL) throws -> Library {
        let library = try JSONDecoder().decode(Library.self, from: Data(contentsOf: source))
        if library.version != 1 { throw CocoaError(.fileReadUnknown) }
        if Set(library.sites.map(\.id)).count != library.sites.count ||
           Set(library.sites.map(\.path)).count != library.sites.count { throw CocoaError(.fileReadCorruptFile) }
        return library
    }

    /// A newer schema, a permission failure or an absent backup must not be
    /// mistaken for a corrupted catalog. Preserve damaged bytes before recovery.
    public func recoverIfCorrupt() throws -> Library {
        do { return try load() }
        catch is DecodingError { return try restoreBackup() }
        catch let error as CocoaError where error.code == .fileReadCorruptFile { return try restoreBackup() }
    }

    private func restoreBackup() throws -> Library {
        let previous = try decode(backup)
        let archive = base.appendingPathComponent("library.damaged-" + UUID().uuidString + ".json")
        try FileManager.default.copyItem(at: file, to: archive)
        try save(previous)
        return previous
    }

    public func save(_ library: Library) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(library)
        if fm.fileExists(atPath: file.path), (try? load()) != nil, let previous = try? Data(contentsOf: file) {
            try? previous.write(to: backup, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
        }
        try data.write(to: file, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
