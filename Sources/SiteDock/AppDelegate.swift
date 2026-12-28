import AppKit
import SwiftUI
import Combine
import SiteDockCore

@MainActor final class SiteDockDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    private(set) var window: NSWindow!
    private(set) var model: DockModel!
    private var quitting = false
    private var readyToQuit = false
    private var statusItem: NSStatusItem?
    private var observation: AnyCancellable?
    private var isTesting = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        var store = LocalStore()
        #if DEBUG
        if let test = ProcessInfo.processInfo.environment["SITEDOCK_TEST_HOME"], !test.isEmpty {
            store = LocalStore(base: URL(fileURLWithPath: test, isDirectory: true))
            isTesting = true
        }
        #endif
        model = DockModel(store: store)
        setupMainMenu()
        let size = NSSize(width: 1240, height: 804)
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.delegate = self
        window.title = "SiteDock"
        window.minSize = NSSize(width: 840, height: 588)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.collectionBehavior = [.fullScreenPrimary, .managed]
        window.tabbingMode = .disallowed
        window.backgroundColor = .windowBackgroundColor
        let host = NSHostingView(rootView: Workspace().environmentObject(model)
            .environment(\.locale, Locale(identifier: "zh_CN")))
        host.safeAreaRegions = []
        host.sizingOptions = []
        window.contentView = host
        window.center()
        if !isTesting { window.setFrameAutosaveName("SiteDockWorkspace") }
        model.window = window
        observation = model.$statuses.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.updateStatusMenu() }
        bringForward()
        model.load()
        #if DEBUG
        if isTesting {
            switch ProcessInfo.processInfo.environment["SITEDOCK_TEST_MODE"] {
            case "ui": Task { @MainActor in await self.runInterfaceChecks() }
            case "capture": self.installCaptureShortcut()
            default: break
            }
        }
        #endif
    }

    @objc func bringForward() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard !isTesting, let window, model != nil else { return }
        model.setWindowVisible(window.occlusionState.contains(.visible))
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        bringForward()
        return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { model.activeCount == 0 }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !quitting, model.activeCount > 0 else { return true }
        let alert = NSAlert()
        alert.messageText = "仍有 \(model.activeCount) 个项目正在运行"
        alert.informativeText = "保持运行后，可从菜单栏的 SiteDock 图标回到项目。退出 SiteDock 会停止本次启动的服务。"
        alert.addButton(withTitle: "保持运行")
        alert.addButton(withTitle: "停止并退出")
        alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: sender) { [weak self] response in
            if response == .alertFirstButtonReturn { self?.window.orderOut(nil) }
            if response == .alertSecondButtonReturn { NSApp.terminate(nil) }
        }
        return false
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !readyToQuit, model != nil else { return .terminateNow }
        guard !quitting else { return .terminateCancel }
        quitting = true
        // A request may come from a sheet completion on the main dispatch queue.
        // Let that stack unwind before waiting for child-process callbacks.
        model.quit { [weak self] in
            self?.readyToQuit = true
            NSApp.terminate(nil)
        }
        return .terminateCancel
    }
    func applicationWillTerminate(_ notification: Notification) {
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
    }

    private func setupMainMenu() {
        let bar = NSMenu()
        func section(_ title: String) -> NSMenu {
            let item = NSMenuItem()
            bar.addItem(item)
            let menu = NSMenu(title: title)
            item.submenu = menu
            return menu
        }
        func item(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String = "",
                  _ modifiers: NSEvent.ModifierFlags = [.command], system: Bool = false) {
            let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: key)
            menuItem.keyEquivalentModifierMask = modifiers
            if !system { menuItem.target = self }
            menu.addItem(menuItem)
        }
        let app = section("SiteDock")
        item(app, "关于 SiteDock", #selector(about))
        item(app, "扫描与设置…", #selector(preferences), ",")
        app.addItem(.separator())
        item(app, "隐藏 SiteDock", #selector(NSApplication.hide(_:)), "h", system: true)
        item(app, "隐藏其他应用", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option], system: true)
        item(app, "显示全部", #selector(NSApplication.unhideAllApplications(_:)), system: true)
        app.addItem(.separator())
        item(app, "退出 SiteDock", #selector(NSApplication.terminate(_:)), "q", system: true)

        let project = section("项目")
        item(project, "添加项目…", #selector(add), "o")
        item(project, "重新扫描", #selector(scan), "r", [.command, .shift])
        item(project, "搜索项目", #selector(search), "k")
        project.addItem(.separator())
        item(project, "启动或停止项目", #selector(toggle), "\r")
        item(project, "重新启动", #selector(restart), "r", [.command, .option])
        item(project, "停止所有项目", #selector(stopAll))
        project.addItem(.separator())
        item(project, "切换收藏", #selector(favorite), "d")
        item(project, "项目设置…", #selector(edit), "i")
        item(project, "在访达中显示", #selector(reveal), "f", [.command, .shift])
        item(project, "上一个项目", #selector(previous), String(UnicodeScalar(NSUpArrowFunctionKey)!), [.command, .option])
        item(project, "下一个项目", #selector(next), String(UnicodeScalar(NSDownArrowFunctionKey)!), [.command, .option])
        project.addItem(.separator())
        item(project, "关闭窗口", #selector(NSWindow.performClose(_:)), "w", system: true)

        let editMenu = section("编辑")
        item(editMenu, "撤销", Selector(("undo:")), "z", system: true)
        item(editMenu, "重做", Selector(("redo:")), "z", [.command, .shift], system: true)
        editMenu.addItem(.separator())
        item(editMenu, "剪切", #selector(NSText.cut(_:)), "x", system: true)
        item(editMenu, "复制", #selector(NSText.copy(_:)), "c", system: true)
        item(editMenu, "粘贴", #selector(NSText.paste(_:)), "v", system: true)
        item(editMenu, "全选", #selector(NSResponder.selectAll(_:)), "a", system: true)

        let view = section("显示")
        item(view, "显示或隐藏项目目录", #selector(sidebar), "\\")
        item(view, "显示或隐藏日志", #selector(logs), "j")
        view.addItem(.separator())
        item(view, "放大网页", #selector(zoomIn), "=")
        item(view, "缩小网页", #selector(zoomOut), "-")
        item(view, "实际大小", #selector(zoomReset), "0")
        view.addItem(.separator())
        item(view, "进入全屏幕", #selector(NSWindow.toggleFullScreen(_:)), "f", [.control, .command], system: true)

        let browser = section("浏览")
        item(browser, "后退", #selector(back), "[")
        item(browser, "前进", #selector(forward), "]")
        item(browser, "刷新网页", #selector(refresh), "r")
        item(browser, "编辑地址", #selector(address), "l")
        item(browser, "保存预览图", #selector(snapshot), "s", [.command, .shift])
        item(browser, "在 Chrome 中打开", #selector(external), "o", [.command, .shift])

        let windows = section("窗口")
        item(windows, "最小化", #selector(NSWindow.performMiniaturize(_:)), "m", system: true)
        item(windows, "缩放", #selector(NSWindow.performZoom(_:)), system: true)
        item(windows, "显示 SiteDock", #selector(bringForward))
        NSApp.windowsMenu = windows
        NSApp.mainMenu = bar
    }

    private func updateStatusMenu() {
        if model.activeCount == 0 {
            if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
            statusItem = nil
            return
        }
        if statusItem == nil {
            statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            statusItem?.button?.image = SiteDockMark.menuIcon()
            statusItem?.button?.imagePosition = .imageLeading
        }
        statusItem?.button?.title = " \(model.activeCount)"
        statusItem?.button?.toolTip = "SiteDock · \(model.activeCount) 个项目"
        let menu = NSMenu()
        menu.addItem(withTitle: "打开 SiteDock", action: #selector(bringForward), keyEquivalent: "").target = self
        menu.addItem(.separator())
        for site in model.library.sites where model.status(site.id).active {
            let state = model.status(site.id)
            let suffix = state.url?.port.map(String.init) ?? state.name
            let item = menu.addItem(withTitle: "\(site.shortName.prefix(30))   ·   \(suffix)", action: #selector(showFromMenu(_:)), keyEquivalent: "")
            item.representedObject = site.id
            item.target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "停止所有项目", action: #selector(stopAll), keyEquivalent: "").target = self
        menu.addItem(withTitle: "停止并退出 SiteDock", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "").target = NSApp
        statusItem?.menu = menu
    }
    @objc private func showFromMenu(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID {
            model.shelf = .all
            model.query = ""
            model.select(id)
            bringForward()
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let model else { return false }
        if item.action == #selector(bringForward) { return true }
        if model.panel != nil || window?.attachedSheet != nil { return false }
        switch item.action {
        case #selector(toggle), #selector(restart), #selector(favorite): return model.selected?.archived == false
        case #selector(edit), #selector(reveal), #selector(logs): return model.selected != nil
        case #selector(stopAll): return model.activeCount > 0
        case #selector(back): return model.browser.canGoBack
        case #selector(forward): return model.browser.canGoForward
        case #selector(refresh), #selector(address), #selector(external), #selector(zoomIn), #selector(zoomOut),
             #selector(zoomReset), #selector(snapshot): return model.visibleURL != nil
        default: return true
        }
    }
    @objc func about() {
        NSApp.orderFrontStandardAboutPanel(options: [.applicationName: "SiteDock", .applicationVersion: "1.0",
            .credits: NSAttributedString(string: "SiteDock · 本机 Web 项目管理器\n通过 Google Chrome 预览本地网站")])
    }
    @objc func preferences() { bringForward(); model.panel = .preferences }
    @objc func add() { model.chooseProject() }
    @objc func scan() { if model.scanActive { model.cancelScan() } else { model.scan() } }
    @objc func search() {
        model.sidebarVisible = true
        DispatchQueue.main.async { self.model.searchFocus += 1 }
    }
    @objc func toggle() { if let site = model.selected { model.toggle(site) } }
    @objc func restart() { if let site = model.selected { model.restart(site) } }
    @objc func stopAll() { model.stopAll() }
    @objc func favorite() { if let site = model.selected { model.toggleFavorite(site) } }
    @objc func edit() { if let site = model.selected { model.edit(site) } }
    @objc func reveal() { if let site = model.selected { model.reveal(site) } }
    @objc func previous() { model.moveSelection(-1) }
    @objc func next() { model.moveSelection(1) }
    @objc func sidebar() { model.sidebarVisible.toggle() }
    @objc func logs() { model.logsVisible.toggle() }
    @objc func zoomIn() { model.browser.adjustZoom(0.1) }
    @objc func zoomOut() { model.browser.adjustZoom(-0.1) }
    @objc func zoomReset() { model.browser.adjustZoom(0) }
    @objc func back() { model.browser.goBack() }
    @objc func forward() { model.browser.goForward() }
    @objc func refresh() { model.browser.reload() }
    @objc func address() { model.addressFocus += 1 }
    @objc func external() { if let url = model.visibleURL { model.openChrome(url) } }
    @objc func snapshot() { model.savePreview() }
}

@main struct SiteDockApp {
    @MainActor static func main() {
        let application = NSApplication.shared
        let delegate = SiteDockDelegate()
        application.setActivationPolicy(.regular)
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}
