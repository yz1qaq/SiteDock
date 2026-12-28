import AppKit
import SwiftUI
import SiteDockCore

struct Ink {
    let dark: Bool
    init(_ dark: Bool) { self.dark = dark }
    private func choose(_ light: LCH, _ darkValue: LCH) -> LCH { dark ? darkValue : light }
    var canvas: LCH { choose(LCH(1), LCH(0.197, 0.003)) }
    var rail: LCH { choose(LCH(0.972), LCH(0.225, 0.004)) }
    var control: LCH { choose(LCH(0.954), LCH(0.265, 0.004)) }
    var hover: LCH { choose(LCH(0.928), LCH(0.292, 0.005)) }
    var line: LCH { choose(LCH(0.895), LCH(0.338, 0.005)) }
    var selection: LCH { choose(LCH(0.927, 0.047, 83), LCH(0.322, 0.038, 82)) }
    var primary: LCH { choose(LCH(0.236, 0.006), LCH(0.954, 0.005)) }
    var subtle: LCH { choose(LCH(0.458, 0.009), LCH(0.768, 0.009)) }
    var muted: LCH { choose(LCH(0.495, 0.006), LCH(0.727, 0.008)) }
    var brand: LCH { choose(LCH(0.487, 0.115, 72), LCH(0.836, 0.148, 82)) }
    var gold: LCH { choose(LCH(0.864, 0.152, 84), LCH(0.865, 0.143, 82)) }
    var onGold: LCH { LCH(0.254, 0.04, 70) }
    var running: LCH { choose(LCH(0.45, 0.114, 155), LCH(0.799, 0.156, 155)) }
    var danger: LCH { choose(LCH(0.488, 0.183, 26), LCH(0.784, 0.133, 26)) }
    var dangerSurface: LCH { choose(LCH(0.966, 0.022, 27), LCH(0.292, 0.044, 27)) }
    var field: LCH { choose(LCH(1), LCH(0.263, 0.003)) }
    var fg: Color { primary.color }
    var dim: Color { subtle.color }
    var faint: Color { muted.color }
    var bg: Color { canvas.color }
    var sidebar: Color { rail.color }
    var separator: Color { line.color }
    var accent: Color { brand.color }
    var green: Color { running.color }
    var red: Color { danger.color }
    func status(_ state: RunStatus) -> Color {
        switch state {
        case .running: return green
        case .starting, .stopping: return accent
        case .failed: return red
        default: return faint
        }
    }
}

private struct InkKey: EnvironmentKey {
    static let defaultValue = Ink(false)
}
extension EnvironmentValues {
    var ink: Ink {
        get { self[InkKey.self] }
        set { self[InkKey.self] = newValue }
    }
}

struct GlyphButton: View {
    @Environment(\.ink) var ink
    @Environment(\.isEnabled) private var enabled
    @State private var hover = false
    let icon: String
    let label: String
    let size: CGFloat
    let active: Bool
    let action: () -> Void
    init(_ icon: String, _ label: String, size: CGFloat = 14, active: Bool = false, action: @escaping () -> Void) {
        self.icon = icon; self.label = label; self.size = size; self.active = active; self.action = action
    }
    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(active ? ink.accent : (hover ? ink.fg : ink.dim))
                .frame(width: 28, height: 28)
                .background((active ? ink.selection.color : hover && enabled ? ink.hover.color : Color.clear), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.42)
        .help(label)
        .accessibilityLabel(label)
        .onHover { hover = $0 }
    }
}

enum ActionKind { case main, secondary, stop, plain }
struct ActionStyle: ButtonStyle {
    @Environment(\.ink) var ink
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduce
    let kind: ActionKind
    var large: Bool = false
    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(configuration: configuration, ink: ink, enabled: enabled, reduce: reduce, kind: kind, large: large)
    }
    private struct StyledLabel: View {
        let configuration: Configuration
        let ink: Ink
        let enabled: Bool
        let reduce: Bool
        let kind: ActionKind
        let large: Bool
        @State private var hover = false
        var fill: Color {
            switch kind {
            case .main: return ink.gold.color
            case .stop: return ink.dangerSurface.color
            case .secondary: return ink.control.color
            case .plain: return hover ? ink.hover.color : .clear
            }
        }
        var body: some View {
            configuration.label
                .font(.system(size: large ? 14 : 12.5, weight: .medium))
                .labelStyle(CompactLabel(gap: large ? 7 : 5))
                .lineLimit(1)
                .foregroundStyle(kind == .main ? ink.onGold.color : (kind == .stop ? ink.red : ink.fg))
                .padding(.horizontal, large ? 19 : 12)
                .frame(height: large ? 38 : 29)
                .background(fill, in: RoundedRectangle(cornerRadius: large ? 9 : 7, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: large ? 9 : 7, style: .continuous)
                        .strokeBorder(kind == .main ? ink.onGold.color.opacity(0.13) : Color.clear, lineWidth: 0.75)
                }
                .brightness(configuration.isPressed ? -0.075 : (hover && enabled ? (ink.dark ? 0.032 : -0.028) : 0))
                .opacity(enabled ? 1 : 0.48)
                .contentShape(Rectangle())
                .onHover { hover = $0 }
                .animation(reduce ? nil : .easeOut(duration: 0.14), value: hover)
        }
    }
}
struct CompactLabel: LabelStyle {
    var gap: CGFloat
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: gap) { configuration.icon; configuration.title }
    }
}

struct SiteIcon: View {
    let site: Site
    var size: CGFloat = 30
    @Environment(\.ink) var ink
    var body: some View {
        let hue = [72.0, 160.0, 195.0, 257.0, 300.0, 353.0, 38.0][site.path.utf8.reduce(0) { ($0 * 31 + Int($1)) % 7 }]
        let fill = (ink.dark ? LCH(0.34, 0.05, hue) : LCH(0.93, 0.037, hue)).color
        let text = (ink.dark ? LCH(0.865, 0.11, hue) : LCH(0.424, 0.106, hue)).color
        let letter = site.shortName.first { $0.isLetter || $0.isNumber }.map { String($0).uppercased() } ?? "/"
        ZStack {
            RoundedRectangle(cornerRadius: min(size * 0.265, 20), style: .continuous).fill(fill)
            Text(letter).font(.system(size: size * (letter.utf8.count > 1 ? 0.48 : 0.53), weight: .semibold, design: .rounded))
                .foregroundStyle(text).lineLimit(1)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct StatusMark: View {
    let state: RunStatus
    @Environment(\.ink) var ink
    var body: some View {
        HStack(spacing: 5) {
            if state == .starting || state == .stopping {
                ProgressView().controlSize(.mini).scaleEffect(0.85)
            } else if state.message != nil {
                Image(systemName: "exclamationmark.circle").font(.system(size: 11, weight: .medium))
            } else {
                Circle().fill(ink.status(state)).frame(width: 6, height: 6)
            }
            Text(state.name).font(.system(size: 11.5, weight: .medium)).fixedSize()
        }
        .foregroundStyle(ink.status(state))
        .accessibilityElement(children: .combine)
    }
}

struct WindowGrab: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { window?.performZoom(nil) }
            else { window?.performDrag(with: event) }
        }
    }
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
struct Hairline: View {
    @Environment(\.ink) var ink
    var vertical = false
    var body: some View {
        if vertical { Rectangle().fill(ink.separator).frame(width: 1) }
        else { Rectangle().fill(ink.separator).frame(height: 1) }
    }
}

func ago(_ date: Date) -> String {
    let seconds = max(0, Date().timeIntervalSince(date))
    let minutes = Int(seconds / 60)
    if minutes < 1 { return "刚刚" }
    if minutes < 60 { return "\(minutes) 分钟前" }
    if minutes < 1440 { return "\(minutes/60) 小时前" }
    let days = minutes/1440
    if days < 30 { return "\(days) 天前" }
    if days < 365 { return "\(days/30) 个月前" }
    return "\(days/365) 年前"
}
