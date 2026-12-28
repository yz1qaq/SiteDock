import Darwin
import Foundation

/// Read-only discovery. Breadth-first traversal finds the top-level repositories
/// before a deep directory reaches one of the safety limits.
public struct ProjectScanner: Sendable {
    private static let maxFolders = 50_000
    private static let maxDepth = 12
    // Only an explicit root can request access to these privacy-protected home folders.
    private static let protectedHome: Set<String> = ["desktop", "documents", "downloads", "public"]
    private static let systemFolders: Set<String> = ["private", "usr", "bin", "sbin", "dev", "opt", "network", "etc", "var"]
    private static let ignored: Set<String> = [
        "applications", "library", "system", "volumes", "pictures", "music", "movies",
        "cores", "lost+found", "mobile documents", "cloudstorage", "homebrew", "cellar", "deriveddata",
        "node_modules", "bower_components", "vendor", "pods", "carthage", "venv", "env", "__pycache__",
        "site-packages", "dist-packages", "miniconda3", "anaconda3", "miniforge3", "python.framework",
        "dist", "build", "target", "coverage", "out", "output", "outputs", "htmlcov", "tmp", "temp",
        "cache", "caches", "logs", "log", "runtime.local", "artifacts", "tests", "test", "testdata",
        "fixtures", "__tests__", "__snapshots__", "e2e", "playwright-report", "storybook-static",
        "doc", "docs", "documentation", "examples", "samples", "templates", "benchmarks", "worktrees",
        "lib", "libs", "types", "test-support", "__mocks__", "references", "third_party", "third-party",
        "thirdparty", "external", "deps", "roms",
        "checkpoints", "dataset", "datasets", "weights", "uploads", "backups", "assets", "images",
        "screenshots", "builds", "obj", "bazel-bin", "node-gyp", "packages-cache", "pkgcache"
    ]
    private static let bundleSuffixes = [
        ".app", ".bundle", ".framework", ".xcframework", ".xcassets", ".xcworkspace", ".xcodeproj",
        ".pages", ".photoslibrary", ".photolibrary", ".key", ".numbers", ".dsym", ".pkg",
        ".playground", ".playgroundbook", ".xctest", ".sparsebundle", ".vst", ".vst3", ".localized"
    ]
    private static let projectChildren: Set<String> = [
        "web", "admin", "api", "backend", "server", "frontend", "client", "ui", "public", "static", "src",
        "app", "pages", "www", "wwwroot", "lib", "resources", "scripts", "cmd", "site"
    ]

    public init() {}

    /// Apply the same root policy to previously indexed records. Removing a special
    /// root (for example Documents) must hide it even if the home root remains.
    static func includes(path: String, from root: String) -> Bool {
        if root == path { return true }
        let prefix = root == "/" ? "/" : root + "/"
        guard path.hasPrefix(prefix) else { return false }
        let parts = path.dropFirst(prefix.count).split(separator: "/")
        guard parts.count <= maxDepth, let first = parts.first?.lowercased() else { return false }
        if root == NSHomeDirectory() && protectedHome.contains(first) { return false }
        if root == "/" && systemFolders.contains(first) { return false }
        for part in parts {
            let name = part.lowercased()
            if name.hasPrefix(".") || ignored.contains(name) || bundleSuffixes.contains(where: name.hasSuffix) { return false }
        }
        return true
    }

    public func scan(
        roots: [String],
        excluding: [String] = [],
        isCancelled: @escaping () -> Bool = { false },
        progress: @escaping (Int, Int) -> Void = { _, _ in }
    ) -> ScanReport {
        let excluded = excluding.compactMap(Self.normalizedPath)
        let home = Self.normalizedPath(NSHomeDirectory())
        var report = ScanReport()
        var queue: [(path: String, depth: Int, siblings: [String])] = []
        var paths = Set<String>()
        var visited = Set<ScannerDirectory.Identity>()
        func enqueue(_ path: String, _ depth: Int, siblings: [String] = []) {
            guard paths.insert(path).inserted,
                  !excluded.contains(where: { path == $0 || path.hasPrefix($0 == "/" ? "/" : $0 + "/") })
            else { return }
            guard queue.count < Self.maxFolders else { report.limited = true; return }
            queue.append((path, depth, siblings))
        }

        for path in roots.compactMap(Self.normalizedPath) { enqueue(path, 0) }
        var cursor = 0
        while cursor < queue.count {
            if isCancelled() { break }
            let (path, depth, siblings) = queue[cursor]
            cursor += 1
            guard let directory = ScannerDirectory(path: path, excluded: excluded) else { report.unreadable += 1; continue }
            guard depth == 0 || !directory.isHidden, visited.insert(directory.identity).inserted else { continue }
            report.visited += 1
            if report.visited.isMultiple(of: 100) { progress(report.visited, report.projects.count) }
            guard directory.list(isCancelled: isCancelled) else {
                if !isCancelled() { report.unreadable += 1 }
                continue
            }
            if directory.truncated { report.limited = true }
            // A regular .git file usually points to another checkout's worktree or a submodule.
            if depth > 0 && directory.files.contains(".git") { continue }
            // A stray HTML download should not turn the home directory or its
            // protected folders into a static server.
            let broadRoot = path == home || path == "/" || (depth == 0 &&
                (path as NSString).deletingLastPathComponent == home &&
                Self.protectedHome.contains((path as NSString).lastPathComponent.lowercased()))
            let project = broadRoot ? nil : directory.detect(explicitRoot: depth == 0, siblings: siblings)
            let hasUI = project == nil && directory.hasFrontEndChild
            if let project {
                report.projects.append(project)
                progress(report.visited, report.projects.count)
            }
            // Child services may use a relative data directory at the repository
            // root. Pass only names already visible inside this scan's scope.
            let visible = broadRoot ? [] : directory.children.filter { !directory.isExcluded($0) }
            for child in directory.children.sorted() {
                let name = child.lowercased()
                guard !(path == home && Self.protectedHome.contains(name)),
                      !(path == "/" && Self.systemFolders.contains(name)),
                      !Self.ignored.contains(name), !Self.bundleSuffixes.contains(where: { name.hasSuffix($0) }),
                      !(name == "pkg" && path.hasSuffix("/go")),
                      !(name == "mod" && path.hasSuffix("/pkg")),
                      !(hasUI && ["backend", "api", "server", "src"].contains(name)),
                      !(project != nil && Self.projectChildren.contains(name))
                else { continue }
                guard depth < Self.maxDepth, queue.count < Self.maxFolders else { report.limited = true; break }
                enqueue((path == "/" ? "" : path) + "/" + child, depth + 1, siblings: visible)
            }
        }
        progress(report.visited, report.projects.count)
        return report
    }

    /// Detect a single directory, without descending into unrelated children.
    public func detect(at path: String) -> Detection? {
        guard let path = Self.normalizedPath(path), let folder = ScannerDirectory(path: path),
              folder.list(isCancelled: { false }) else { return nil }
        return folder.detect()
    }

    private static func normalizedPath(_ path: String) -> String? {
        guard !path.isEmpty, !path.utf8.contains(0) else { return nil }
        let expanded = (path as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL.path
    }
}

/// Opening with O_NOFOLLOW_ANY closes the gap between enumerating a name and
/// reading it. No symlink, special file, or manifest script is ever evaluated.
final class ScannerDirectory {
    struct Identity: Hashable {
        let device: dev_t
        let inode: ino_t
    }
    private let fd: Int32
    private let excluded: [String]
    let path: String
    let identity: Identity
    let isHidden: Bool
    private let folderModified: Date
    private(set) var files = Set<String>()
    private(set) var children: [String] = []
    private(set) var truncated = false
    private var hasDotVenv = false
    private var modified: Date?
    private var cache = [String: String]()
    private static let htmlNames = ["index.html", "index.htm", "home.html", "main.html", "app.html", "default.html"]
    static let nodeFiles = ["server.js", "server.mjs", "server.cjs", "app.js", "app.mjs", "app.cjs", "index.js", "index.mjs", "index.cjs"]
    private static let markers: Set<String> = Set(nodeFiles).union([
        "package.json", "Makefile", "makefile", "index.html", "index.htm", "index.php", "go.mod",
        "manage.py", "main.py", "app.py", "server.py", "serve.py", "run.py", "streamlit_app.py",
        "artisan", "Gemfile"
    ])

    init?(path: String, excluded: [String] = []) {
        self.excluded = excluded
        // Foundation canonicalizes these system aliases even when the original path
        // begins with /private. Supply their real paths to O_NOFOLLOW_ANY.
        let aliases = ["/var", "/tmp", "/etc"]
        let real = aliases.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) ? "/private" + path : path
        let fd = Darwin.open(real, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_flags & UInt32(SF_DATALESS) == 0 else {
            Darwin.close(fd)
            return nil
        }
        self.path = path
        self.fd = fd
        isHidden = info.st_flags & UInt32(UF_HIDDEN) != 0
        identity = .init(device: info.st_dev, inode: info.st_ino)
        folderModified = Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec))
    }

    deinit { Darwin.close(fd) }

    func list(isCancelled: () -> Bool) -> Bool {
        let copy = fcntl(fd, F_DUPFD_CLOEXEC, 0)
        guard copy >= 0 else { return false }
        guard let dir = fdopendir(copy) else { Darwin.close(copy); return false }
        defer { closedir(dir) }
        var count = 0
        while true {
            errno = 0
            guard let entry = readdir(dir) else { return errno == 0 }
            count += 1
            if count.isMultiple(of: 256) && isCancelled() { return false }
            if count > 100_000 { truncated = true; return true }
            let kind = Int32(entry.pointee.d_type)
            guard kind == DT_REG || kind == DT_DIR || kind == DT_UNKNOWN else { continue }
            let length = Int(entry.pointee.d_namlen)
            guard let name = withUnsafePointer(to: &entry.pointee.d_name, {
                $0.withMemoryRebound(to: CChar.self, capacity: length + 1) { String(validatingUTF8: $0) }
            }) else { continue }
            if name == ".venv" && kind == DT_DIR { hasDotVenv = true }
            guard !name.hasPrefix(".") || name == ".git" else { continue }
            if kind == DT_DIR {
                if name != ".git" { children.append(name) }
            } else if kind == DT_REG {
                files.insert(name)
            } else {
                var info = stat()
                guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
                if info.st_mode & S_IFMT == S_IFDIR && name != ".git" { children.append(name) }
                if info.st_mode & S_IFMT == S_IFREG { files.insert(name) }
            }
        }
    }

    /// Check only metadata, never list a virtual environment or read its interpreter.
    /// A symlink named python is normal for a macOS venv.
    func virtualPython() -> String? {
        for folder in [".venv", "venv"] where folder == ".venv" ? hasDotVenv : children.contains(folder) {
            let name = folder + "/bin/python"
            guard !isExcluded(name) else { continue }
            let bin = openat(fd, folder + "/bin", O_DIRECTORY | O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY)
            guard bin >= 0 else { continue }
            defer { Darwin.close(bin) }
            var info = stat()
            if fstatat(bin, "python", &info, AT_SYMLINK_NOFOLLOW) == 0,
               info.st_mode & S_IFMT == S_IFREG || info.st_mode & S_IFMT == S_IFLNK { return name }
        }
        return nil
    }

    func isExcluded(_ name: String) -> Bool {
        guard !excluded.isEmpty else { return false }
        let fullPath = path + "/" + name
        return excluded.contains(where: { fullPath == $0 || fullPath.hasPrefix($0 + "/") })
    }

    /// All relative paths are either known project markers or individual directory
    /// entries. Keep reads bounded even for generated HTML and minified bundles.
    func text(_ name: String) -> String {
        if let cached = cache[name] { return cached }
        guard files.contains(name) || name.contains("/"), !isExcluded(name) else { return "" }
        let file = openat(fd, name, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        guard file >= 0 else { return "" }
        defer { Darwin.close(file) }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_flags & UInt32(SF_DATALESS | UF_HIDDEN) == 0 else { return "" }
        let limit = name == "package.json" ? 524_288 : 98_304
        let size = max(0, min(limit, Int(info.st_size)))
        var data = [UInt8](repeating: 0, count: size)
        let bytes = Darwin.read(file, &data, size)
        guard bytes > 0, !data.prefix(bytes).contains(0) else { return "" }
        let value = String(decoding: data.prefix(bytes), as: UTF8.self)
        modified = max(modified ?? .distantPast, Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec)))
        cache[name] = value
        return value
    }

    func detect(explicitRoot: Bool = true, siblings: [String] = []) -> Detection? {
        let htmlFiles = explicitRoot ? files.filter { $0.lowercased().hasSuffix(".html") || $0.lowercased().hasSuffix(".htm") } : []
        let index = Self.htmlNames.first(where: { files.contains($0) }) ?? (htmlFiles.count == 1 ? htmlFiles.first : nil)
        guard index != nil || !files.isDisjoint(with: Self.markers) else { return nil }
        let manifest = NodeManifest(text("package.json"))
        let makefile = text(files.contains("Makefile") ? "Makefile" : "makefile")
        if let project = makeProject(makefile, manifest: manifest) { return project }
        if let manifest, let project = nodeProject(manifest) { return project }
        if let project = serviceProject(explicitRoot: explicitRoot, siblings: siblings) { return project }
        guard let index else { return nil }
        let html = text(index)
        guard html.matches(#"(?i)<(?:!doctype\s+html|html|head|title|body|meta|div|main|h1|script|section|p|canvas|svg)\b"#) else { return nil }
        if html.matches(#"(?i)(?:<%|src=["'][^"']+\.(tsx?|jsx|vue)["'])"#) || manifest?.framework != nil {
            return project("前端项目", "", reason: "页面需要构建，请检查并填写启动命令。")
        }
        let encoded = index.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-._~"))) ?? index
        let title = html.capture(#"(?is)<title\b[^>]*>([^<]{1,512})</title\s*>"#)
        return project("静态网页", "", reason: "检测到 \(index)，使用本地静态服务。", isStatic: true,
                       entry: index == "index.html" ? "/" : "/" + encoded, name: title)
    }

    func project(_ framework: String, _ command: String, port: Int? = nil, reason: String,
                 isStatic: Bool = false, entry: String = "/", name: String? = nil) -> Detection {
        let title = pageTitle(fallback: name)
        return Detection(path: path, title: title, framework: framework, command: command, port: port,
                         reason: reason, modified: modified ?? folderModified, isStatic: isStatic, entryPath: entry)
    }
}
