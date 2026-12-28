import AppKit
import SwiftUI
import SiteDockCore

struct PreviewSurface: NSViewRepresentable {
    let browser: ChromePreview
    func makeNSView(context: Context) -> ChromeCanvas { ChromeCanvas(browser) }
    func updateNSView(_ view: ChromeCanvas, context: Context) { view.syncCanvasSize() }
    static func dismantleNSView(_ view: ChromeCanvas, coordinator: ()) { view.detach() }
}

/// A native input client lets macOS drive the system IME (including candidate
/// selection). Only the text the user commits is forwarded as committed text.
final class ChromeCanvas: NSView, NSTextInputClient {
    let browser: ChromePreview
    private var tracking: NSTrackingArea?
    private var marked = ""
    private var selection = NSRange(location: 0, length: 0)
    private var lastPoint = CGPoint(x: 40, y: 50)
    private var currentKey: NSEvent?
    private var activeKeys = Set<UInt16>()
    private var holdMask = 0
    private var hoverPoint: CGPoint?
    private var cursorScheduled = false
    private var currentCursor = NSCursor.arrow

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var isOpaque: Bool { true }

    init(_ browser: ChromePreview) {
        self.browser = browser
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        layer?.contentsGravity = .resize
        layer?.magnificationFilter = .linear
        setAccessibilityElement(true)
        setAccessibilityLabel("Google Chrome 实时网页")
        setAccessibilityRole(.group)
        setAccessibilityHelp("按回车或点击网页可输入。可用外部 Chrome 打开以使用完整辅助功能。")
        browser.onFrame = { [weak self] frame in self?.drawFrame(frame) }
        drawFrame(browser.latestImage)
    }
    required init?(coder: NSCoder) { nil }

    func detach() {
        tracking.map(removeTrackingArea)
        tracking = nil
        layer?.contents = nil
    }

    private func drawFrame(_ frame: CGImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contents = frame
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncCanvasSize()
        window?.acceptsMouseMovedEvents = true
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        syncCanvasSize()
    }
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncCanvasSize()
    }
    override func layout() {
        super.layout()
        syncCanvasSize()
    }
    func syncCanvasSize() {
        browser.resize(width: bounds.width, height: bounds.height, scale: Double(window?.backingScaleFactor ?? 2))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited,
                                                      .inVisibleRect, .cursorUpdate, .enabledDuringMouseDrag], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    private func flags(_ event: NSEvent) -> Int {
        let f = event.modifierFlags
        return (f.contains(.option) ? 1 : 0) | (f.contains(.control) ? 2 : 0) |
               (f.contains(.command) ? 4 : 0) | (f.contains(.shift) ? 8 : 0)
    }

    private func pointer(_ event: NSEvent, _ kind: String, _ button: String, _ buttons: Int) {
        let p = convert(event.locationInWindow, from: nil)
        if kind == "mousePressed" {
            window?.makeFirstResponder(self)
            inputContext?.discardMarkedText()
            lastPoint = p
            unmarkText()
        }
        holdMask = buttons
        browser.mouse(kind, x: p.x, y: p.y, button: button, buttons: buttons,
                      clicks: kind == "mouseMoved" ? 0 : max(1, event.clickCount), modifiers: flags(event))
    }
    override func mouseDown(with e: NSEvent) { pointer(e, "mousePressed", "left", 1) }
    override func mouseUp(with e: NSEvent) { pointer(e, "mouseReleased", "left", 0) }
    override func mouseDragged(with e: NSEvent) { pointer(e, "mouseMoved", "left", 1) }
    override func mouseMoved(with e: NSEvent) {
        pointer(e, "mouseMoved", "none", 0)
        hoverPoint = convert(e.locationInWindow, from: nil)
        scheduleCursor()
    }
    override func cursorUpdate(with event: NSEvent) { currentCursor.set() }
    private func scheduleCursor() {
        guard !cursorScheduled, hoverPoint != nil else { return }
        cursorScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.055) { [weak self] in
            guard let self else { return }
            self.cursorScheduled = false
            guard let point = self.hoverPoint, self.window != nil else { return }
            self.browser.cursorAt(x: point.x, y: point.y) { [weak self] name in
                guard let self, let window = self.window, window.isKeyWindow, self.hoverPoint != nil else { return }
                let mouse = self.convert(window.mouseLocationOutsideOfEventStream, from: nil)
                guard self.visibleRect.contains(mouse) else { return }
                switch name {
                case "pointer": self.currentCursor = .pointingHand
                case "text", "vertical-text": self.currentCursor = .iBeam
                case "grab": self.currentCursor = .openHand
                case "grabbing": self.currentCursor = .closedHand
                case "not-allowed", "no-drop": self.currentCursor = .operationNotAllowed
                case "crosshair": self.currentCursor = .crosshair
                case "ew-resize", "col-resize": self.currentCursor = .resizeLeftRight
                case "ns-resize", "row-resize": self.currentCursor = .resizeUpDown
                default: self.currentCursor = .arrow
                }
                self.currentCursor.set()
            }
        }
    }
    override func mouseExited(with e: NSEvent) {
        hoverPoint = nil
        currentCursor = .arrow
        if holdMask == 0 { browser.mouse("mouseMoved", x: -2, y: -2) }
        NSCursor.arrow.set()
    }
    override func rightMouseDown(with e: NSEvent) { pointer(e, "mousePressed", "right", 2) }
    override func rightMouseUp(with e: NSEvent) { pointer(e, "mouseReleased", "right", 0) }
    override func otherMouseDown(with e: NSEvent) { pointer(e, "mousePressed", "middle", 4) }
    override func otherMouseUp(with e: NSEvent) { pointer(e, "mouseReleased", "middle", 0) }
    override func scrollWheel(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let factor: Double = event.hasPreciseScrollingDeltas ? -1 : -36
        browser.mouse("mouseWheel", x: point.x, y: point.y, modifiers: flags(event),
                      dx: event.scrollingDeltaX * factor, dy: event.scrollingDeltaY * factor)
    }
    override func magnify(with event: NSEvent) {
        if abs(event.magnification) > 0.015 { browser.adjustZoom(event.magnification > 0 ? 0.1 : -0.1) }
    }

    private static let special: [UInt16: (String, String, Int)] = [
        36: ("Enter", "Enter", 13), 76: ("Enter", "NumpadEnter", 13), 48: ("Tab", "Tab", 9),
        51: ("Backspace", "Backspace", 8), 53: ("Escape", "Escape", 27), 117: ("Delete", "Delete", 46),
        123: ("ArrowLeft", "ArrowLeft", 37), 124: ("ArrowRight", "ArrowRight", 39),
        125: ("ArrowDown", "ArrowDown", 40), 126: ("ArrowUp", "ArrowUp", 38),
        115: ("Home", "Home", 36), 119: ("End", "End", 35), 116: ("PageUp", "PageUp", 33), 121: ("PageDown", "PageDown", 34),
        122: ("F1", "F1", 112), 120: ("F2", "F2", 113), 99: ("F3", "F3", 114), 118: ("F4", "F4", 115),
        96: ("F5", "F5", 116), 97: ("F6", "F6", 117), 98: ("F7", "F7", 118), 100: ("F8", "F8", 119),
        101: ("F9", "F9", 120), 109: ("F10", "F10", 121), 103: ("F11", "F11", 122), 111: ("F12", "F12", 123)
    ]
    private static let physical: [UInt16: (String, Int)] = [
        49: ("Space", 32), 24: ("Equal", 187), 27: ("Minus", 189), 33: ("BracketLeft", 219),
        30: ("BracketRight", 221), 42: ("Backslash", 220), 41: ("Semicolon", 186),
        39: ("Quote", 222), 43: ("Comma", 188), 47: ("Period", 190), 44: ("Slash", 191), 50: ("Backquote", 192)
    ]
    private func dispatch(_ event: NSEvent, up: Bool = false, text: String = "") {
        let special = Self.special[event.keyCode]
        let characters = event.charactersIgnoringModifiers ?? text
        let base = event.characters(byApplyingModifiers: [])?.uppercased() ?? characters.uppercased()
        let scalar = Int(base.unicodeScalars.first?.value ?? 0)
        let key = special?.0 ?? characters
        let code = special?.1 ?? Self.physical[event.keyCode]?.0 ??
            ((48...57).contains(scalar) ? "Digit" + base : (65...90).contains(scalar) ? "Key" + base : "")
        let vk = special?.2 ?? Self.physical[event.keyCode]?.1 ?? (scalar < 128 ? scalar : 0)
        if up { activeKeys.remove(event.keyCode) } else { activeKeys.insert(event.keyCode) }
        browser.key(up ? "keyUp" : (text.isEmpty ? "rawKeyDown" : "keyDown"), key: key, code: code,
                    virtualKey: vk, modifiers: flags(event), text: text, repeatKey: !up && event.isARepeat)
    }
    override func keyDown(with event: NSEvent) {
        if marked.isEmpty && (Self.special[event.keyCode] != nil || event.modifierFlags.contains(.control) || event.modifierFlags.contains(.command)) {
            let isEnter = event.keyCode == 36 || event.keyCode == 76
            dispatch(event, text: isEnter ? "\r" : "")
        } else {
            currentKey = event
            interpretKeyEvents([event])
            currentKey = nil
        }
    }
    override func keyUp(with event: NSEvent) {
        if activeKeys.contains(event.keyCode) { dispatch(event, up: true) }
    }
    override func doCommand(by selector: Selector) {
        if let currentKey { dispatch(currentKey) }
    }
    override func resignFirstResponder() -> Bool {
        if !marked.isEmpty { browser.compose("", start: 0, end: 0); marked = "" }
        activeKeys.removeAll()
        return super.resignFirstResponder()
    }
    @objc func copy(_ sender: Any?) { transfer(cut: false) }
    @objc func cut(_ sender: Any?) { transfer(cut: true) }
    private func transfer(cut: Bool) {
        browser.copySelection(cut: cut) { text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }
    @objc func paste(_ sender: Any?) {
        if let value = NSPasteboard.general.string(forType: .string) { browser.insert(value) }
    }
    override func selectAll(_ sender: Any?) { command("a", "selectAll") }
    private func command(_ key: String, _ name: String) {
        let code = "Key" + key.uppercased()
        let vk = Int(key.uppercased().unicodeScalars.first?.value ?? 0)
        browser.key("rawKeyDown", key: key, code: code, virtualKey: vk, modifiers: 4, commands: [name])
        browser.key("keyUp", key: key, code: code, virtualKey: vk, modifiers: 4)
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.modifierFlags.contains(.command) else { return false }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "a": selectAll(nil)
        case "x": cut(nil)
        case "c": copy(nil)
        case "v": paste(nil)
        case "z": command("z", event.modifierFlags.contains(.shift) ? "redo" : "undo")
        default: return false
        }
        return true
    }

    private func plain(_ value: Any) -> String {
        (value as? NSAttributedString)?.string ?? (value as? String ?? "")
    }
    func insertText(_ string: Any, replacementRange: NSRange) {
        let text = plain(string)
        if marked.isEmpty, let event = currentKey, event.characters == text, text.utf16.count == 1 {
            dispatch(event, text: text)
        } else {
            browser.insert(text)
        }
        marked = ""
        selection = NSRange(location: 0, length: 0)
    }
    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        marked = plain(string)
        selection = selectedRange
        let start = min(selectedRange.location, marked.utf16.count)
        browser.compose(marked, start: start, end: min(marked.utf16.count, start + selectedRange.length))
        inputContext?.invalidateCharacterCoordinates()
    }
    func unmarkText() {
        if !marked.isEmpty { browser.insert(marked); marked = "" }
    }
    func selectedRange() -> NSRange { selection }
    func markedRange() -> NSRange { marked.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: 0, length: marked.utf16.count) }
    func hasMarkedText() -> Bool { !marked.isEmpty }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        guard range.location != NSNotFound, NSMaxRange(range) <= marked.utf16.count else { return nil }
        actualRange?.pointee = range
        return NSAttributedString(string: (marked as NSString).substring(with: range))
    }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let rect = NSRect(x: lastPoint.x, y: lastPoint.y, width: 3, height: 20)
        return window?.convertToScreen(convert(rect, to: nil)) ?? .zero
    }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }
}
