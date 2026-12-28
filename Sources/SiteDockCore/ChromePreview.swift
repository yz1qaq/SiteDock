import Foundation
import Combine
import CoreGraphics
import ImageIO

public enum LocalSite {
    public static func allows(_ url: URL, port: Int? = nil) -> Bool {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.user == nil, url.password == nil,
              let host = url.host?.lowercased(),
              ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host) else { return false }
        let actual = url.port ?? (scheme == "https" ? 443 : 80)
        return (1...65535).contains(actual) && (port == nil || actual == port)
    }

    public static func resolve(_ text: String, base: URL) -> URL? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.utf8.count <= 8192 else { return nil }
        if !s.hasPrefix("/") && !s.hasPrefix("#") && !s.hasPrefix("?") && !s.contains("://") {
            s = (base.scheme ?? "http") + "://" + s
        }
        guard let url = URL(string: s, relativeTo: base)?.absoluteURL,
              allows(url, port: base.port ?? (base.scheme == "https" ? 443 : 80)) else { return nil }
        return url
    }
}

public struct ChromeDialog {
    public let type: String
    public let text: String
    public let defaultValue: String
}

/// Chrome's DevTools pipe is private to this process. No project page gets a
/// native message handler. Navigation and input stay scoped to the selected local site.
@MainActor public final class ChromePreview: ObservableObject {
    @Published public private(set) var address = ""
    @Published public private(set) var title = ""
    @Published public private(set) var loading = false
    @Published public private(set) var hasFrame = false
    @Published public private(set) var canGoBack = false
    @Published public private(set) var canGoForward = false
    @Published public private(set) var error: String?
    public private(set) var latestImage: CGImage?
    public private(set) var currentSite: URL?
    public private(set) var projectID: UUID?
    public private(set) var browserVersion = ""
    public var onFrame: ((CGImage?) -> Void)?
    public var onNotice: ((String) -> Void)?
    public var onExternal: ((URL) -> Void)?
    public var onDialog: ((ChromeDialog, @escaping (Bool, String?) -> Void) -> Void)?
    public var onFile: ((Bool, @escaping ([String]) -> Void) -> Void)?
    public var onPageReady: ((UUID, String) -> Void)?

    private var transport: ChromeTransport?
    private var generation = UUID()
    private var serial = 0
    private var session: String?
    private var pageTarget: String?
    private var mainFrame: String?
    private var pending: [Int: (Message) -> Void] = [:]
    private var pendingEdits = 0
    private var queuedSelection: (() -> Void)?
    private var width = 1040, height = 710
    private var scale = 1.0
    private var zoom = 1.0
    private var zoomedWidth: Int { max(1, Int((Double(width) / zoom).rounded())) }
    private var zoomedHeight: Int { max(1, Int((Double(height) / zoom).rounded())) }
    private var dark = false
    private var reducedMotion = false
    private var resizing: DispatchWorkItem?
    private var refreshFrame: DispatchWorkItem?
    private var titleRefreshScheduled = false
    private let decodeQueue = DispatchQueue(label: "SiteDock.chrome.decode", qos: .userInteractive)
    private var frameSerial = 0
    private var renderedSerial = 0
    private var historyIndex = 0
    private var history: [Int] = []
    private var ready = false
    private var paused = false
    private var lastPopup: (String, Date)?
    public init() {}

    public func open(project: UUID, url: URL, profiles: URL, chromePath: String = "") {
        close()
        guard LocalSite.allows(url) else { error = "预览仅支持本机的网站。"; return }
        projectID = project
        currentSite = url
        address = url.absoluteString
        loading = true
        let token = generation
        guard let executable = ChromeLocation.executable(chromePath) else {
            fail(ChromeFailure.unavailable.localizedDescription); return
        }
        do {
            let profile = profiles.appendingPathComponent(project.uuidString, isDirectory: true)
            transport = try ChromeTransport(executable: executable, profile: profile, onMessage: { [weak self] message in
                DispatchQueue.main.async {
                    guard let self, self.generation == token else { return }
                    self.accept(message)
                }
            }, onExit: { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self, self.generation == token else { return }
                    self.fail("Chrome 预览已退出。可以重新连接，网站服务仍在运行。")
                }
            })
            bootstrap()
            DispatchQueue.main.asyncAfter(deadline: .now() + 16) { [weak self] in
                guard let self, self.generation == token, !self.paused, !self.hasFrame, self.error == nil else { return }
                self.fail("还没收到网页画面。请检查服务日志，或者重新连接 Chrome。")
            }
        } catch { fail(error.localizedDescription) }
    }

    public func close() {
        generation = UUID()
        resizing?.cancel()
        refreshFrame?.cancel()
        titleRefreshScheduled = false
        if let transport {
            transport.send(["id": 0, "method": "Browser.close"])
            transport.terminate()
        }
        transport = nil
        session = nil
        pageTarget = nil
        mainFrame = nil
        pending.removeAll()
        pendingEdits = 0
        queuedSelection = nil
        loading = false
        ready = false
        paused = false
        error = nil
        title = ""
        address = ""
        latestImage = nil
        frameSerial = 0
        renderedSerial = 0
        hasFrame = false
        history.removeAll()
        canGoBack = false
        canGoForward = false
        lastPopup = nil
        projectID = nil
        currentSite = nil
        zoom = 1.0
        onFrame?(nil)
    }

    private func fail(_ message: String) {
        loading = false
        error = message
    }

    @discardableResult
    private func call(_ method: String, _ args: Message = [:], root: Bool = false,
                      _ completion: ((Message) -> Void)? = nil) -> Int {
        guard let transport, root || session != nil else { return -1 }
        serial += 1
        var request: Message = ["id": serial, "method": method, "params": args]
        if !root { request["sessionId"] = session }
        if let completion { pending[serial] = completion }
        transport.send(request)
        return serial
    }

    private func bootstrap() {
        call("Browser.getVersion", root: true) { [weak self] result in
            self?.browserVersion = result["product"] as? String ?? ""
        }
        call("Browser.setDownloadBehavior", ["behavior": "deny", "eventsEnabled": true], root: true)
        call("Target.getTargets", root: true) { [weak self] result in
            guard let self else { return }
            if let page = (result["targetInfos"] as? [Message])?.first(where: { $0["type"] as? String == "page" && $0["url"] as? String == "about:blank" }),
               let target = page["targetId"] as? String { self.attach(target) }
            else {
                self.call("Target.createTarget", ["url": "about:blank"], root: true) { [weak self] reply in
                    guard let target = reply["targetId"] as? String else { self?.fail("无法创建新的 Chrome 页面。"); return }
                    self?.attach(target)
                }
            }
        }
    }

    private func attach(_ target: String) {
        pageTarget = target
        call("Target.attachToTarget", ["targetId": target, "flatten": true], root: true) { [weak self] result in
            guard let self, let session = result["sessionId"] as? String else {
                self?.fail("无法连接 Chrome 标签页。"); return
            }
            self.session = session
            self.call("Page.enable")
            self.call("Page.bringToFront")
            self.call("Page.setInterceptFileChooserDialog", ["enabled": true])
            self.call("Target.setDiscoverTargets", ["discover": true], root: true)
            self.call("Emulation.setFocusEmulationEnabled", ["enabled": true])
            self.setMetrics()
            self.applyMedia()
            self.call("Page.getFrameTree") { [weak self] result in
                guard let self, let site = self.currentSite else { return }
                self.mainFrame = ((result["frameTree"] as? Message)?["frame"] as? Message)?["id"] as? String
                self.call("Fetch.enable", ["patterns": [["urlPattern": "*", "resourceType": "Document", "requestStage": "Request"]]])
                self.beginStream()
                self.navigate(site)
            }
        }
    }

    private func setMetrics() {
        let density = min(2.0, max(1.0, scale * zoom), 2880 / Double(zoomedWidth), 2000 / Double(zoomedHeight))
        call("Emulation.setDeviceMetricsOverride", ["width": zoomedWidth, "height": zoomedHeight,
              "deviceScaleFactor": density, "mobile": false, "screenWidth": zoomedWidth, "screenHeight": zoomedHeight])
    }

    /// Leave the actual document, scroll position and unsaved form state intact.
    /// Only the visible site sends frames back to the Mac window.
    public func pauseStream() {
        guard !paused else { return }
        paused = true
        refreshFrame?.cancel()
        call("Page.stopScreencast")
        call("Emulation.setFocusEmulationEnabled", ["enabled":false])
    }

    public func resumeStream() {
        guard paused else { return }
        paused = false
        call("Emulation.setFocusEmulationEnabled", ["enabled":true])
        call("Page.bringToFront")
        beginStream()
        updateHistory()
        scheduleStill()
    }

    private func beginStream() {
        guard !paused else { return }
        call("Page.startScreencast", ["format": "jpeg", "quality": 89, "everyNthFrame": 1,
                                      "maxWidth": 2880, "maxHeight": 2000])
    }

    public func resize(width: Double, height: Double, scale: Double) {
        guard width >= 160, height >= 100 else { return }
        let w = min(5120, Int(width.rounded())), h = min(3840, Int(height.rounded()))
        guard w != self.width || h != self.height || scale != self.scale else { return }
        self.width = w; self.height = h; self.scale = scale
        guard session != nil else { return }
        resizing?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.setMetrics()
            self.scheduleStill()
        }
        resizing = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.085, execute: work)
    }

    public func adjustZoom(_ delta: Double) {
        zoom = delta == 0 ? 1.0 : min(2.5, max(0.5, (10 * (zoom + delta)).rounded() / 10))
        setMetrics()
        scheduleStill()
        onNotice?("网页缩放 \(Int((zoom * 100).rounded()))%")
    }

    public func setAppearance(dark: Bool, reduceMotion: Bool) {
        self.dark = dark
        self.reducedMotion = reduceMotion
        applyMedia()
    }

    private func applyMedia() {
        call("Emulation.setEmulatedMedia", ["features": [
            ["name": "prefers-color-scheme", "value": dark ? "dark" : "light"],
            ["name": "prefers-reduced-motion", "value": reducedMotion ? "reduce" : "no-preference"]
        ]])
    }

    public func visit(_ text: String) {
        guard let base = currentSite, let url = LocalSite.resolve(text, base: base) else {
            onNotice?("地址栏只接受当前项目的本地地址或页面路径。"); return
        }
        navigate(url)
    }

    private func navigate(_ url: URL) {
        loading = true; error = nil
        call("Page.navigate", ["url": url.absoluteString]) { [weak self] reply in
            if let failure = reply["errorText"] as? String, failure != "net::ERR_ABORTED" {
                self?.fail("页面暂时无法访问。\(failure)")
            }
        }
    }

    public func reload() {
        guard session != nil else { return }
        if error != nil, let url = currentSite { navigate(url); return }
        loading = true
        call("Page.reload", ["ignoreCache": true])
    }

    public func goBack() { navigateHistory(-1) }
    public func goForward() { navigateHistory(1) }
    private func navigateHistory(_ direction: Int) {
        let newIndex = historyIndex + direction
        guard history.indices.contains(newIndex), history[newIndex] >= 0 else { return }
        call("Page.navigateToHistoryEntry", ["entryId": history[newIndex]])
    }

    private func updateHistory() {
        call("Page.getNavigationHistory") { [weak self] result in
            guard let self, let entries = result["entries"] as? [Message], let index = result["currentIndex"] as? Int,
                  entries.indices.contains(index) else { return }
            self.historyIndex = index
            self.history = entries.map { item in
                guard let string = item["url"] as? String, let url = URL(string: string),
                      LocalSite.allows(url, port: self.currentSite?.port) else { return -1 }
                return item["id"] as? Int ?? -1
            }
            self.canGoBack = index > 0 && self.history[index-1] >= 0
            self.canGoForward = index+1 < self.history.count && self.history[index+1] >= 0
            if self.history[index] >= 0 { self.address = entries[index]["url"] as? String ?? self.address }
        }
    }

    private func updateTitleSoon() {
        guard !titleRefreshScheduled, ready, !paused else { return }
        titleRefreshScheduled = true
        let token = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { [weak self] in
            guard let self, token == self.generation else { return }
            self.titleRefreshScheduled = false
            self.call("Runtime.evaluate", ["expression": "document.title.slice(0,240)", "returnByValue": true]) { [weak self] result in
                guard let self, let text = (result["result"] as? Message)?["value"] as? String,
                      !text.isEmpty, self.title != text else { return }
                self.title = text
            }
        }
    }

    private func scheduleStill() {
        updateTitleSoon()
        refreshFrame?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.ready, !self.paused else { return }
            let before = self.frameSerial
            self.call("Page.captureScreenshot", ["format": "png", "fromSurface": true]) { [weak self] result in
                guard let self, self.frameSerial == before, let image = result["data"] as? String else { return }
                self.decode(image)
            }
        }
        refreshFrame = work
        // A blinking caret produces frames about twice a second. The stream is
        // already Retina-sized, so only refine a still page after it settles.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.68, execute: work)
    }

    private func decode(_ data: String, ack: Int? = nil) {
        let token = generation
        frameSerial += 1
        let number = frameSerial
        decodeQueue.async { [weak self] in
            let image: CGImage? = autoreleasepool {
                guard let payload = Data(base64Encoded: data),
                      let source = CGImageSourceCreateWithData(payload as CFData, nil) else { return nil }
                return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
            }
            DispatchQueue.main.async {
                guard let self, self.generation == token else { return }
                if let ack { self.call("Page.screencastFrameAck", ["sessionId": ack]) }
                guard let image, number > self.renderedSerial, self.ready else { return }
                self.renderedSerial = number
                self.latestImage = image
                self.onFrame?(image)
                if !self.hasFrame { self.hasFrame = true }
            }
        }
    }

    private func accept(_ message: Message) {
        if let id = message["id"] as? Int {
            if let callback = pending.removeValue(forKey: id) {
                callback(message["result"] as? Message ?? [:])
            }
            return
        }
        guard let method = message["method"] as? String, let args = message["params"] as? Message else { return }
        switch method {
        case "Page.screencastFrame":
            guard let id = args["sessionId"] as? Int else { return }
            guard ready, !paused, let payload = args["data"] as? String else {
                call("Page.screencastFrameAck", ["sessionId": id]); return
            }
            decode(payload, ack: id)
            scheduleStill()
        case "Page.frameNavigated":
            guard let frame = args["frame"] as? Message, frame["parentId"] == nil,
                  let s = frame["url"] as? String, let url = URL(string: s),
                  LocalSite.allows(url, port: currentSite?.port) else { return }
            mainFrame = frame["id"] as? String
            address = s; ready = true; error = nil
            updateHistory()
            scheduleStill()
        case "Page.navigatedWithinDocument":
            if args["frameId"] as? String == mainFrame { updateHistory() }
        case "Page.frameStartedLoading":
            if args["frameId"] as? String == mainFrame { loading = true }
        case "Page.frameStoppedLoading", "Page.loadEventFired":
            if method == "Page.frameStoppedLoading" && args["frameId"] as? String != mainFrame { return }
            loading = false
            guard ready else { return }
            updateHistory()
            scheduleStill()
            if let projectID { onPageReady?(projectID, address) }
        case "Target.targetInfoChanged", "Target.targetCreated":
            guard let target = args["targetInfo"] as? Message, target["type"] as? String == "page",
                  let id = target["targetId"] as? String else { return }
            if id == pageTarget {
                let value = String((target["title"] as? String ?? "").prefix(240))
                if value != title { title = value }
            } else if target["openerId"] as? String == pageTarget {
                call("Target.closeTarget", ["targetId": id], root: true)
            }
        case "Page.windowOpen":
            if let s = args["url"] as? String, let url = URL(string: s) { handleNewWindow(url) }
        case "Fetch.requestPaused": handleRequest(args)
        case "Page.javascriptDialogOpening": handleDialog(args)
        case "Page.fileChooserOpened": handleFile(args)
        case "Browser.downloadWillBegin":
            onNotice?("如需下载文件，请在外部 Chrome 中打开此页。")
        case "Inspector.targetCrashed", "Target.targetCrashed":
            fail("Chrome 页面意外关闭，请重新连接。")
        default: break
        }
    }

    private func handleRequest(_ args: Message) {
        guard let id = args["requestId"] as? String else { return }
        if let s = (args["request"] as? Message)?["url"] as? String, let url = URL(string: s),
           (args["frameId"] as? String == mainFrame || mainFrame == nil),
           !LocalSite.allows(url, port: currentSite?.port) {
            call("Fetch.failRequest", ["requestId": id, "errorReason": "Aborted"])
            loading = false
            if (args["request"] as? Message)?["method"] as? String == "GET" { handleNewWindow(url) }
            else { onNotice?("已阻止网页跳转到项目外部。") }
        } else {
            call("Fetch.continueRequest", ["requestId": id])
        }
    }

    private func handleNewWindow(_ url: URL) {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.user == nil, url.password == nil else { return }
        if let lastPopup, lastPopup.0 == url.absoluteString, Date().timeIntervalSince(lastPopup.1) < 1 { return }
        lastPopup = (url.absoluteString, Date())
        if LocalSite.allows(url, port: currentSite?.port) { navigate(url) }
        else { onExternal?(url) }
    }

    private func handleDialog(_ args: Message) {
        let token = generation
        let info = ChromeDialog(type: args["type"] as? String ?? "alert",
                                text: String((args["message"] as? String ?? "").prefix(1600)),
                                defaultValue: String((args["defaultPrompt"] as? String ?? "").prefix(1024)))
        guard let onDialog else { call("Page.handleJavaScriptDialog", ["accept": false]); return }
        onDialog(info) { [weak self] accept, value in
            guard let self, self.generation == token else { return }
            self.call("Page.handleJavaScriptDialog", ["accept": accept, "promptText": value ?? ""])
        }
    }

    private func handleFile(_ args: Message) {
        guard let node = args["backendNodeId"] as? Int else { return }
        let token = generation
        onFile?(args["mode"] as? String == "selectMultiple") { [weak self] paths in
            guard let self, self.generation == token else { return }
            self.call("DOM.setFileInputFiles", ["backendNodeId": node, "files": paths])
        }
    }

    // Coordinates use a top-left origin and the view's size in logical points.
    public func mouse(_ type: String, x: Double, y: Double, button: String = "none", buttons: Int = 0,
                      clicks: Int = 0, modifiers: Int = 0, dx: Double = 0, dy: Double = 0) {
        var args: Message = ["type": type, "x": x/zoom, "y": y/zoom, "button": button,
                             "buttons": buttons, "modifiers": modifiers, "clickCount": clicks]
        if type == "mouseWheel" { args["deltaX"] = dx/zoom; args["deltaY"] = dy/zoom }
        call("Input.dispatchMouseEvent", args)
    }

    public func insert(_ text: String) {
        guard !text.isEmpty else { return }
        call("Input.insertText", ["text": text])
    }

    public func compose(_ text: String, start: Int, end: Int) {
        call("Input.imeSetComposition", ["text": text, "selectionStart": start, "selectionEnd": end])
    }

    public func key(_ type: String, key: String, code: String, virtualKey: Int, modifiers: Int = 0,
                    text: String = "", repeatKey: Bool = false, commands: [String] = []) {
        var args: Message = ["type": type, "key": key, "code": code, "windowsVirtualKeyCode": virtualKey,
                             "modifiers": modifiers, "autoRepeat": repeatKey]
        if !text.isEmpty { args["text"] = text; args["unmodifiedText"] = text }
        if commands.isEmpty { call("Input.dispatchKeyEvent", args); return }
        guard session != nil else { return }
        args["commands"] = commands
        pendingEdits += 1
        call("Input.dispatchKeyEvent", args) { [weak self] _ in
            guard let self else { return }
            self.pendingEdits -= 1
            if self.pendingEdits == 0 {
                let read = self.queuedSelection
                self.queuedSelection = nil
                read?()
            }
        }
    }

    /// Cursor metadata only. No native API is registered in the page.
    public func cursorAt(x: Double, y: Double, completion: @escaping (String) -> Void) {
        guard ready, !paused, x.isFinite, y.isFinite else { completion("auto"); return }
        let script = """
        (() => {
            const el = document.elementFromPoint(\(Int(x / zoom)), \(Int(y / zoom)));
            if (!el) return 'auto';
            const value = getComputedStyle(el).cursor;
            if (value !== 'auto') return value;
            return el.matches('input:not([type]), input[type=text], input[type=search], textarea, [contenteditable=true]') ? 'text' : 'auto';
        })()
        """
        call("Runtime.evaluate", ["expression": script, "returnByValue": true]) { response in
            completion((response["result"] as? Message)?["value"] as? String ?? "auto")
        }
    }

    /// Only used in response to the user's explicit Copy or Cut command.
    public func copySelection(cut: Bool = false, _ callback: @escaping (String) -> Void) {
        // Input and Runtime use different queues inside Chromium. A quick ⌘A,
        // ⌘C sequence must wait for the renderer to apply the selection.
        if pendingEdits > 0 {
            queuedSelection = { [weak self] in self?.copySelection(cut: cut, callback) }
            return
        }
        let expression = """
        (()=>{const e=document.activeElement;
        if(e && e.type==='password')return '';
        if(e && typeof e.selectionStart==='number')return e.value.slice(e.selectionStart,e.selectionEnd);
        return String(window.getSelection()||'')})()
        """
        call("Runtime.evaluate", ["expression": expression, "returnByValue": true]) { [weak self] result in
            guard let value = (result["result"] as? Message)?["value"] as? String, !value.isEmpty else { return }
            callback(value)
            if cut { self?.key("rawKeyDown", key: "Delete", code: "Delete", virtualKey: 46, commands: ["deleteForward"]) }
        }
    }
}
