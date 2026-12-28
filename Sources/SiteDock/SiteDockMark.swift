import AppKit

/// The left bar is the project rail. The open right arc completes the D in Dock.
/// Both the Finder icon and the menu bar template use this 1024-unit drawing.
enum SiteDockMark {
    static func render(in context: CGContext, rail: CGColor, arc: CGColor, small: Bool) {
        let edge: CGFloat = small ? 457 : 435
        let stem = CGPath(roundedRect: CGRect(x: 266, y: 264, width: 120, height: 496),
                          cornerWidth: 39, cornerHeight: 39, transform: nil)
        let curve = CGMutablePath()
        curve.move(to: .init(x: edge, y: 728))
        curve.addQuadCurve(to: .init(x: edge + 32, y: 760), control: .init(x: edge, y: 760))
        curve.addLine(to: .init(x: 533, y: 760))
        curve.addCurve(to: .init(x: 795, y: 512), control1: .init(x: 690, y: 760), control2: .init(x: 795, y: 659))
        curve.addCurve(to: .init(x: 533, y: 264), control1: .init(x: 795, y: 365), control2: .init(x: 690, y: 264))
        curve.addLine(to: .init(x: edge + 32, y: 264))
        curve.addQuadCurve(to: .init(x: edge, y: 296), control: .init(x: edge, y: 264))
        curve.addLine(to: .init(x: edge, y: 352))
        curve.addQuadCurve(to: .init(x: edge + 32, y: 384), control: .init(x: edge, y: 384))
        curve.addLine(to: .init(x: 527, y: 384))
        curve.addCurve(to: .init(x: 668, y: 512), control1: .init(x: 619, y: 384), control2: .init(x: 668, y: 434))
        curve.addCurve(to: .init(x: 527, y: 640), control1: .init(x: 668, y: 590), control2: .init(x: 619, y: 640))
        curve.addLine(to: .init(x: edge + 32, y: 640))
        curve.addQuadCurve(to: .init(x: edge, y: 672), control: .init(x: edge, y: 640))
        curve.closeSubpath()
        context.setFillColor(rail)
        context.addPath(stem)
        context.fillPath()
        context.setFillColor(arc)
        context.addPath(curve)
        context.fillPath()
    }

    static func menuIcon() -> NSImage {
        let icon = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { bounds in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            context.translateBy(x: bounds.midX, y: bounds.midY)
            context.scaleBy(x: 15 / 529, y: 15 / 529)
            context.translateBy(x: -530, y: -512)
            render(in: context, rail: .black, arc: .black, small: true)
            context.restoreGState()
            return true
        }
        icon.isTemplate = true
        icon.accessibilityDescription = "SiteDock"
        return icon
    }
}
