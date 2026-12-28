import Foundation
import SiteDockCore
import CoreGraphics
import ImageIO

struct CheckFailure: Error, CustomStringConvertible {
    var description: String
    init(_ message: String) { description = message }
}
func require(_ ok: @autoclosure () -> Bool, _ message: String) throws {
    if !ok() { throw CheckFailure(message) }
    print("✓ \(message)")
}

@main struct Checks {
    @MainActor static func main() async {
        do {
            try require(LocalSite.allows(URL(string: "http://[::1]:8080")!), "支持 IPv6 回环地址")
            try require(LocalSite.allows(URL(string: "http://localhost:8080")!), "支持 localhost")
            let base = URL(string: "http://127.0.0.1:7878/")!
            for invalid in ["https://example.org", "file:///etc/passwd", "javascript:alert(1)", "http://127.0.0.1.attacker.test:7878", "//localhost:7474", "http://user@localhost:7878"] {
                try require(LocalSite.resolve(invalid, base: base) == nil, "拒绝跨项目或非本地地址 \(invalid)")
            }
            try require(LocalSite.resolve("/guide?case=1", base: base)?.absoluteString == "http://127.0.0.1:7878/guide?case=1", "可输入本地路径")
            try libraryChecks()
            try await browser()
            print("Core checks passed")
        } catch {
            fputs("检查失败：\(error)\n", stderr)
            exit(1)
        }
    }

    @MainActor static func browser() async throws {
        let sandbox = FileManager.default.temporaryDirectory.appendingPathComponent("SiteDock-Checks-" + UUID().uuidString)
        let publicDir = sandbox.appendingPathComponent("web")
        try FileManager.default.createDirectory(at: publicDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let document = """
        <!doctype html><meta charset="utf-8"><title>加载中</title>
        <style>*{margin:0;box-sizing:border-box}body{height:3000px;background:rgb(233,240,248);font:24px system-ui}
        input,a,button{display:block;width:400px;height:70px;font:24px system-ui}</style>
        <input id="field" aria-label="搜索"><a href="/detail.html">详情</a>
        <button onclick="window.open('https://example.org/out','_blank')">外部链接</button>
        <script>
        const field=document.querySelector('input');
        field.value=localStorage.getItem('saved')||'';
        document.title='测试 '+(field.value||'首页');
        field.oninput=()=>{localStorage.setItem('saved',field.value);document.title='输入 '+field.value};
        window.addEventListener('scroll',()=>{if(scrollY>50)document.title='已滚动'});
        </script>
        """
        try document.write(to: publicDir.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        try "<!doctype html><meta charset=utf-8><title>详情页</title><p>这是第二页</p>".write(to: publicDir.appendingPathComponent("detail.html"), atomically: true, encoding: .utf8)
        let server = Process()
        let portPipe = Pipe()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        server.currentDirectoryURL = publicDir
        server.arguments = ["-u", "-c", """
        import http.server
        class Handler(http.server.SimpleHTTPRequestHandler):
            def end_headers(self):
                self.send_header("Content-Security-Policy", "frame-ancestors 'none'")
                super().end_headers()
        srv = http.server.ThreadingHTTPServer(("127.0.0.1",0),Handler)
        print(srv.server_port,flush=True)
        srv.serve_forever()
        """]
        server.standardOutput = portPipe
        server.standardError = FileHandle.nullDevice
        try server.run()
        defer { if server.isRunning { server.terminate(); server.waitUntilExit() } }
        guard let raw = String(data: portPipe.fileHandleForReading.availableData, encoding: .utf8),
              let port = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let url = URL(string: "http://127.0.0.1:\(port)/") else { throw CheckFailure("临时服务没有返回端口") }
        let chrome = ChromePreview()
        let profiles = sandbox.appendingPathComponent("Chrome")
        let id = UUID()
        var external: URL?
        var frames = 0
        var sizes: [Int] = []
        chrome.onExternal = { external = $0 }
        chrome.onFrame = { if let frame = $0 { frames += 1; sizes.append(frame.width) } }
        chrome.onNotice = { print($0) }
        defer { chrome.close() }
        func wait(_ label: String, seconds: TimeInterval = 5, until: () -> Bool) async throws {
            let end = Date().addingTimeInterval(seconds)
            while !until(), Date() < end {
                if let error = chrome.error { throw CheckFailure("\(label) \(error)") }
                try await Task.sleep(nanoseconds: 40_000_000)
            }
            guard until() else {
                if let image = chrome.latestImage, let file = CGImageDestinationCreateWithURL(URL(fileURLWithPath: ".build/failed-frame.png") as CFURL, "public.png" as CFString, 1, nil) { CGImageDestinationAddImage(file, image, nil); CGImageDestinationFinalize(file) }
                throw CheckFailure("\(label) 超时。\(chrome.browserVersion) \(chrome.address) 标题=\(chrome.title), 帧=\(frames), error=\(chrome.error ?? "-")")
            }
            print("✓ \(label)")
        }
        func click(_ y: Double) {
            chrome.mouse("mousePressed", x: 80, y: y, button: "left", buttons: 1, clicks: 1)
            chrome.mouse("mouseReleased", x: 80, y: y, button: "left", clicks: 1)
        }
        chrome.resize(width: 860, height: 570, scale: 2)
        chrome.open(project: id, url: url, profiles: profiles)
        try await wait("本机 Chrome 渲染禁止 iframe 的网站", seconds: 18) { chrome.hasFrame && chrome.title == "测试 首页" }
        print("   \(chrome.browserVersion) \(chrome.latestImage!.width)×\(chrome.latestImage!.height)")
        try require(chrome.browserVersion.hasPrefix("Chrome/"), "Chrome.app 返回版本")
        var cursor = ""
        chrome.cursorAt(x: 55, y: 34) { cursor = $0 }
        try await wait("输入框指针") { cursor == "text" }
        chrome.cursorAt(x: 55, y: 100) { cursor = $0 }
        try await wait("超链接指针") { cursor == "pointer" }
        try await wait("高分辨率静态帧") { (chrome.latestImage?.width ?? 0) >= 1700 }
        let startInput = sizes.count
        click(32)
        chrome.compose("shiz", start: 4, end: 4)
        chrome.insert("本地网页你好")
        try await wait("点击、输入法组合和中文输入") { chrome.title == "输入 本地网页你好" }
        try await Task.sleep(nanoseconds: 1_150_000_000)
        let inputFrames = sizes.dropFirst(startInput)
        try require(!inputFrames.isEmpty && inputFrames.allSatisfy { $0 >= 1700 }, "输入过程保持 Retina 清晰度")
        chrome.key("rawKeyDown", key: "a", code: "KeyA", virtualKey: 65, modifiers: 4, commands: ["selectAll"])
        chrome.key("keyUp", key: "a", code: "KeyA", virtualKey: 65, modifiers: 4)
        var selection = ""
        chrome.copySelection { selection = $0 }
        try await wait("全选、复制") { selection == "本地网页你好" }
        click(108)
        try await wait("页面链接与历史记录") { chrome.title == "详情页" && chrome.canGoBack }
        chrome.goBack()
        try await wait("后退恢复输入内容") { chrome.title.contains("本地网页你好") && chrome.canGoForward }
        chrome.goForward()
        try await wait("前进") { chrome.title == "详情页" }
        chrome.goBack()
        try await wait("返回主页") { chrome.title.contains("本地网页你好") && !chrome.loading }
        click(180)
        try await wait("外链交由原生界面确认") { external?.host == "example.org" }
        chrome.mouse("mouseWheel", x: 300, y: 265, dy: 350)
        try await wait("滚轮滚动") { chrome.title == "已滚动" }
        chrome.resize(width: 790, height: 550, scale: 1)
        try await wait("重设预览画布尺寸") { chrome.latestImage?.width == 790 && chrome.latestImage?.height == 550 }
        chrome.open(project: UUID(), url: url, profiles: profiles)
        try await wait("同端口新项目拥有独立浏览数据", seconds: 15) { chrome.title == "测试 首页" && chrome.hasFrame }
        chrome.open(project: id, url: url, profiles: profiles)
        try await wait("切回原项目保留上次浏览数据", seconds: 15) { chrome.title.contains("本地网页你好") && chrome.hasFrame }
        chrome.close()
        try await Task.sleep(nanoseconds: 650_000_000)
    }
}
