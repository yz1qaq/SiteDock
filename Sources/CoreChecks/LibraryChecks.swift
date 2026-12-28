import Foundation
import SiteDockCore

extension Checks {
    static func libraryChecks() throws {
        let fileManager = FileManager.default
        let sandbox = fileManager.temporaryDirectory.appendingPathComponent("SiteDock-Catalog-" + UUID().uuidString)
        try fileManager.createDirectory(at: sandbox, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: sandbox) }
        let store = LocalStore(base: sandbox.appendingPathComponent("catalog"))
        let project = sandbox.appendingPathComponent("中文目录")
        try fileManager.createDirectory(at: project, withIntermediateDirectories: true)
        let server = project.appendingPathComponent("server.py")
        try Data("print(1)".utf8).write(to: server)
        let metadata = Detection(path: project.path, title: "英语小站 · 每天一篇", framework: "Python",
                                 command: "python3 server.py --port {port}", port: 7901)
        var catalog = Library(roots: [sandbox.path])
        try require(catalog.merge([metadata, metadata]) == 1, "重叠扫描根不会产生重复项目")
        var site = catalog.sites[0]
        try require(catalog.inScope(site), "项目在扫描范围内")
        try require(site.shortName == "英语小站" && site.subtitle == "每天一篇", "从页面标题提取用途")
        try require(site.launch.validationMessage == nil, "默认配置有效")
        let oldMark = site.launchFingerprint()
        try Data("print(2)".utf8).write(to: server)
        try require(site.launchFingerprint() != oldMark, "脚本修改后失效原信任")
        site.trustedFingerprint = site.launchFingerprint()
        site.favorite = true
        site.archived = true
        site.note = "阅读笔记"
        site.name = "读一篇"
        site.tags = ["学习", "静心"]
        site.settings = LaunchSettings(isStatic: false, command: "npm run dev", port: 3333,
                                      backend: Backend(command: "npm run backend", port: 8123))
        try require(site.launchFingerprint() != site.trustedFingerprint, "更换启动方式时需要重新信任")
        try require(site.matches("英语 读一篇 学习 8123") && site.matches("中文目录 python") && !site.matches("不匹配"), "按原始标题、路径、别名、端口和标签搜索")
        var bad = site.launch
        bad.backend?.port = 3333
        try require(bad.validationMessage != nil, "拒绝前后端同端口")
        bad.backend = nil
        bad.port = 66000
        try require(bad.validationMessage != nil, "拒绝非法端口")
        bad.port = 3333
        bad.entryPath = "//outside"
        try require(bad.validationMessage != nil, "入口只能为本地相对路径")
        catalog.sites[0] = site
        catalog.lastSelection = site.id
        try store.save(catalog)
        var changed = metadata
        changed.title = "改过的标题"
        try require(catalog.merge([changed]) == 0, "重新扫描按路径合并")
        let item = catalog.sites[0]
        try require(item.id == site.id && item.archived && item.favorite && item.settings == site.settings &&
                    item.detection.title == changed.title && item.name == site.name, "保留备注、归档、启动配置和稳定 ID")
        try store.save(catalog)
        let read = try store.load()
        try require(read == catalog, "项目库重新打开可完整恢复")
        let permission = try fileManager.attributesOfItem(atPath: store.file.path)[.posixPermissions] as? NSNumber
        try require(permission?.intValue == 0o600, "本地记录仅当前用户可读写")
        let damage = Data("invalid json".utf8)
        try damage.write(to: store.file)
        let recovered = try store.recoverIfCorrupt()
        let quarantined = try fileManager.contentsOfDirectory(at: store.base, includingPropertiesForKeys: nil)
            .first(where: { $0.lastPathComponent.hasPrefix("library.damaged-") })
        let previousBytes = try quarantined.map { try Data(contentsOf: $0) }
        try require(recovered.sites == [site] && previousBytes == damage, "从备份恢复并保留损坏原件")
        var newer = recovered
        newer.version = 99
        try JSONEncoder().encode(newer).write(to: store.file)
        var refused = false
        do { _ = try store.recoverIfCorrupt() } catch { refused = true }
        let future = try JSONDecoder().decode(Library.self, from: Data(contentsOf: store.file))
        try require(refused && future == newer, "不会回滚或覆盖新版本数据")
        catalog.excluded = [project.path]
        try require(!catalog.inScope(site), "排除范围同时隐藏已有扫描项")
        catalog.roots = [NSHomeDirectory()]
        let docFolder = NSHomeDirectory() + "/Documents"
        var doc = site
        doc.detection.path = docFolder + "/project"
        try require(!catalog.inScope(doc), "默认主目录不覆盖受保护目录")
        catalog.roots.append(docFolder)
        try require(catalog.inScope(doc), "显式添加文稿范围后重新显示")
        let ansi = "\u{1B}[31m错误\u{1B}[0m\r\nA\u{1B}]8;;https://example.org\u{7}链接\u{1B}]8;;\u{1B}\\\tB\rC\0\u{8}"
        try require(LogCleaner.clean(ansi) == "错误\nA链接\tB\nC", "终端色彩、标题、链接和控制字符清理")
    }
}
