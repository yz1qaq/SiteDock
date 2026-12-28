import AppKit
import SwiftUI

struct LCH {
    let l: Double
    let c: Double
    let h: Double
    init(_ lightness: Double, _ chroma: Double = 0, _ hue: Double = 80) {
        l = lightness; c = chroma; h = hue
    }
    var srgb: (Double, Double, Double) {
        let a = c * cos(h * .pi / 180)
        let b = c * sin(h * .pi / 180)
        let x = pow(l + 0.3963377774 * a + 0.2158037573 * b, 3)
        let y = pow(l - 0.1055613458 * a - 0.0638541728 * b, 3)
        let z = pow(l - 0.0894841775 * a - 1.2914855480 * b, 3)
        func gamma(_ linear: Double) -> Double {
            min(1, max(0, linear <= 0.0031308 ? 12.92 * linear : 1.055 * pow(linear, 1 / 2.4) - 0.055))
        }
        return (gamma(4.0767416621*x - 3.3077115913*y + 0.2309699292*z),
                gamma(-1.2684380046*x + 2.6097574011*y - 0.3413193965*z),
                gamma(-0.0041960863*x - 0.7034186147*y + 1.707614701*z))
    }
    var ns: NSColor {
        let rgb = srgb
        return NSColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
    }
    var color: Color { Color(nsColor: ns) }
    var luminance: Double {
        let (r,g,b) = srgb
        func channel(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v+0.055)/1.055, 2.4) }
        return 0.2126*channel(r) + 0.7152*channel(g) + 0.0722*channel(b)
    }
    func contrast(with other: LCH) -> Double {
        (max(luminance,other.luminance)+0.05) / (min(luminance,other.luminance)+0.05)
    }
}
