import AppKit

@main struct SiteDockIcon {
    static func main() throws {
        let dest = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        for nominal in [16, 32, 128, 256, 512] {
            for scale in 1...2 {
                let pixels = nominal * scale
                let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                           bytesPerRow: 0, bitsPerPixel: 0)!
                let graphics = NSGraphicsContext(bitmapImageRep: rep)!
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = graphics
                let c = graphics.cgContext
                c.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
                draw(c, pixels: CGFloat(pixels))
                NSGraphicsContext.restoreGraphicsState()
                let name = "icon_\(nominal)x\(nominal)" + (scale == 2 ? "@2x" : "") + ".png"
                try rep.representation(using: .png, properties: [:])!.write(to: dest.appendingPathComponent(name))
            }
        }
    }

    static func draw(_ c: CGContext, pixels: CGFloat) {
        // Keep a solid face and a predictable silhouette. A heavily rounded
        // inset tile can acquire a second backing plate in the macOS Dock.
        let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                          cornerWidth: 185, cornerHeight: 185, transform: nil)
        let ink = LCH(0.235, 0.011, 248).ns
        c.saveGState()
        c.setShadow(offset: .init(width: 0, height: -10 * pixels / 1024), blur: pixels * 27 / 1024,
                    color: NSColor.black.withAlphaComponent(0.28).cgColor)
        c.addPath(tile)
        c.setFillColor(ink.cgColor)
        c.fillPath()
        c.restoreGState()
        if pixels <= 32 {
            c.translateBy(x: 512, y: 512)
            c.scaleBy(x: 1.08, y: 1.08)
            c.translateBy(x: -512, y: -512)
        }
        SiteDockMark.render(in: c, rail: LCH(0.805, 0.162, 77).ns.cgColor,
                            arc: LCH(0.996, 0.003, 86).ns.cgColor, small: pixels <= 32)
    }
}
