#if DEBUG
import AppKit
import SiteDockCore

private struct UICheckError: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
}

extension SiteDockDelegate {
    func installCaptureShortcut() {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.modifierFlags.contains([.command, .shift]) && event.charactersIgnoringModifiers?.lowercased() == "p" {
                self?.capture("manual")
                return nil
            }
            return event
        }
    }
    func capture(_ name: String) {
        guard let root = (window.attachedSheet ?? window).contentView,
              let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds) else { return }
        root.cacheDisplay(in: root.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: model.store.base.appendingPathComponent(name + ".png"))
    }

    private func findCanvas(in view: NSView?) -> ChromeCanvas? {
        guard let view else { return nil }
        if let canvas = view as? ChromeCanvas { return canvas }
        for child in view.subviews { if let canvas = findCanvas(in: child) { return canvas } }
        return nil
    }

    private func pause(_ ms: Int = 320) async { try? await Task.sleep(nanoseconds: UInt64(ms)*1_000_000) }

    private func expect(_ label: String, timeout: Double = 5, _ check: () -> Bool) async throws {
        let end = Date().addingTimeInterval(timeout)
        while !check(), Date() < end { await pause(55) }
        if !check() {
            capture("failure")
            throw UICheckError(label + "。预览：" + (model.browser.error ?? "-") + "；日志：" + model.selectedLog.suffix(650))
        }
        print("✓ " + label)
    }

    private func fakeMouse(at point: NSPoint, canvas: ChromeCanvas) {
        let position = canvas.convert(point, to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(with: type, location: position, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                window.sendEvent(event)
            }
        }
    }

    func runInterfaceChecks() async {
        do {
            try await interfaceChecks()
            try "ok\n".write(to: model.store.base.appendingPathComponent("passed"), atomically: true, encoding: .utf8)
            print("Interface checks passed")
        } catch {
            print("界面检查失败：\(error)")
        }
        NSApp.terminate(nil)
    }

    private func interfaceChecks() async throws {
        for dark in [false, true] {
            let ink = Ink(dark)
            for text in [ink.primary, ink.muted, ink.subtle, ink.brand, ink.running, ink.danger] {
                for bg in [ink.canvas, ink.rail, ink.control, ink.selection] {
                    let ratio = text.contrast(with: bg)
                    if ratio < (text.l == ink.primary.l ? 7 : 4.5) {
                        throw UICheckError("对比度不足 \(dark ? "暗" : "亮") \(text) on \(bg): \(ratio)")
                    }
                }
            }
            guard ink.onGold.contrast(with: ink.gold) >= 7, ink.danger.contrast(with: ink.dangerSurface) >= 4.5 else {
                throw UICheckError("按钮对比度不足")
            }
        }
        print("✓ 明暗两套管理界面的文字和按钮对比度")
        try await expect("项目扫描结束", timeout: 12) { !self.model.scanActive }
        window.setContentSize(.init(width: 1240, height: 804))
        window.appearance = NSAppearance(named: .aqua)
        await pause(480)
        capture("workspace")
        window.appearance = NSAppearance(named: .darkAqua)
        await pause()
        capture("dark")
        window.appearance = NSAppearance(named: .aqua)
        guard let project = model.library.sites.first(where: { $0.folder == "Test Site" && $0.path.hasPrefix(model.store.base.path + "/") }),
              let second = model.library.sites.first(where: { $0.folder == "SampleWeb" && $0.path.hasPrefix(model.store.base.path + "/") })
        else { throw UICheckError("需要 scripts/ui-test.sh 生成的隔离样本") }
        model.select(project.id)
        model.query = "Test Site"
        try await expect("搜索路径") { self.model.displayed.map(\.id) == [project.id] }
        model.query = ""
        model.toggleFavorite(project)
        model.chooseShelf(.favorites)
        try await expect("收藏视图") { self.model.displayed.contains { $0.id == project.id } }
        model.chooseShelf(.all)
        model.select(project.id)
        await pause()
        edit()
        await pause(520)
        capture("edit")
        model.panel = nil
        await pause(480)
        preferences()
        await pause(520)
        capture("settings")
        model.panel = nil
        await pause(480)
        toggle()
        try await expect("静态服务与嵌入式 Chrome 已就绪", timeout: 22) {
            self.model.browser.hasFrame && self.model.browser.title.contains("输入测试")
        }
        await pause(600)
        capture("live")
        guard let canvas = findCanvas(in: window.contentView) else { throw UICheckError("缺少网页画布") }
        bringForward()
        await pause(220)
        fakeMouse(at: NSPoint(x: 65, y: 42), canvas: canvas)
        if window.firstResponder !== canvas {
            print("window key=\(window.isKeyWindow), current responder=\(String(describing: window.firstResponder))")
            await pause(300)
            fakeMouse(at: NSPoint(x: 65, y: 42), canvas: canvas)
        }
        try await expect("真实视图命中并获得焦点") { self.window.firstResponder === canvas }
        canvas.setMarkedText("shi", selectedRange: NSRange(location: 3, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        canvas.insertText("本地网页", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await expect("中文输入经 NSTextInputClient 到网页") { self.model.browser.title == "输入测试 本地网页" }
        if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0) {
            window.sendEvent(event)
            try await expect("键盘事件可输入英文") { self.model.browser.title == "输入测试 本地网页a" }
        }
        logs()
        try await expect("日志展开后 Chrome 重新排版") {
            guard let image = self.model.browser.latestImage else { return false }
            return abs(Double(image.width)/Double(image.height) - canvas.bounds.width/canvas.bounds.height) < 0.01
        }
        await pause(580)
        capture("log")
        logs()
        await pause(350)
        let warmTab = model.browser
        model.select(second.id)
        await pause(280)
        toggle()
        try await expect("脚本首次启动等待信任") {
            if case .trust = self.model.panel { return self.model.status(second.id) == .idle }
            return false
        }
        await pause(480)
        capture("trust")
        guard case let .trust(id, key) = model.panel, id == second.id else { throw UICheckError("信任面板参数") }
        model.confirmTrust(second.id, fingerprint: key)
        try await expect("命令启动的网站可预览", timeout: 22) {
            self.model.browser.hasFrame && self.model.status(second.id).url != nil && self.model.browser.projectID == second.id
        }
        try await expect("多个项目能同时保持运行") { self.model.activeCount == 2 }
        await pause(1200)
        if let title = ProcessInfo.processInfo.environment["SITEDOCK_EXPECT_TITLE"] {
            try await expect("真实站点标题为 " + title, timeout: 12) { self.model.browser.title.contains(title) }
        }
        capture("web")
        let secondTab = model.browser
        model.select(project.id)
        try await expect("重新选中前一个项目时保留原网页会话", timeout: 1) {
            self.model.browser === warmTab && self.model.browser.title == "输入测试 本地网页a"
        }
        await pause(400)
        model.select(second.id)
        try await expect("切回第二个项目直接复用窗口", timeout: 1) {
            self.model.browser === secondTab && self.model.browser.hasFrame
        }
        await pause(400)
        logs()
        await pause(850)
        capture("web-log")
        logs()
        await pause(400)
        model.stop(second.id)
        try await expect("停止命令服务保留静态站") { self.model.activeCount == 1 && self.model.status(project.id).url != nil }
        await pause(330)
        capture("snapshot")
        window.setContentSize(.init(width: 844, height: 592))
        await pause(580)
        capture("compact")
        model.start(model.site(second.id)!)
        try await expect("信任后的项目可一键启动", timeout: 22) {
            self.model.status(second.id).url != nil && self.model.browser.hasFrame && self.model.panel == nil
        }
        model.stop(second.id)
        try await expect("重启后仍可停止") { self.model.status(second.id) == .idle }
        model.archive(model.site(second.id)!)
        model.chooseShelf(.archive)
        try await expect("归档保留源文件") { self.model.displayed.contains { $0.id == second.id } && FileManager.default.fileExists(atPath: second.path) }
        model.archive(model.site(second.id)!)
        model.chooseShelf(.all)
        model.select(project.id)
        try await expect("切换后能读回静态站内容", timeout: 22) { self.model.browser.hasFrame && self.model.browser.title == "输入测试 本地网页a" }
        let roundTrip = try model.store.load()
        guard roundTrip.sites.contains(where: { $0.id == second.id && $0.launches == 2 && $0.snapshotDate != nil && !$0.archived }) else {
            throw UICheckError("项目记录恢复不完整")
        }
        print("✓ 使用记录、归档、快照均已持久化")
        // The final active site exercises the real app shutdown path.
    }
}
#endif
