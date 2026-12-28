import Foundation

/// Normalize complete terminal lines before redaction or presentation. OSC and
/// device-control strings can include arbitrary printable text, not just colors.
public enum LogCleaner {
    public static func clean(_ text: String) -> String {
        enum State { case normal, esc, escInt, csi, osc, dcs }
        var out = ""
        out.reserveCapacity(text.utf8.count)
        var state = State.normal
        var pendingCR = false
        for scalar in text.unicodeScalars {
            let value = scalar.value
            var again = true
            while again {
                again = false
                switch (state, value) {
                case (.normal, 0x1B): state = .esc
                case (.normal, 0x9B): state = .csi
                case (.normal, 0x9D): state = .osc
                case (.normal, 0x90), (.normal, 0x98), (.normal, 0x9E), (.normal, 0x9F): state = .dcs
                case (.normal, 0x0D):
                    if pendingCR { out.append("\n") }
                    pendingCR = true
                case (.normal, 0x0A): pendingCR = false; out.append("\n")
                case (.normal, 0x09), (.normal, 0x20...0x7E), (.normal, 0xA0...0x10FFFF):
                    if pendingCR { out.append("\n"); pendingCR = false }
                    out.unicodeScalars.append(scalar)
                case (.esc, 0x5B): state = .csi
                case (.esc, 0x5D): state = .osc
                case (.esc, 0x50), (.esc, 0x58), (.esc, 0x5E), (.esc, 0x5F): state = .dcs
                case (.esc, 0x20...0x2F), (.escInt, 0x20...0x2F): state = .escInt
                case (.csi, 0x20...0x3F), (.esc, 0x1B): break
                case (.esc, 0x30...0x7E), (.escInt, 0x30...0x7E), (.csi, 0x40...0x7E),
                     (.osc, 0x07), (.osc, 0x9C), (.osc, 0x18), (.osc, 0x1A),
                     (.dcs, 0x9C), (.dcs, 0x18), (.dcs, 0x1A): state = .normal
                case (.osc, 0x1B), (.dcs, 0x1B): state = .esc
                case (.esc, _), (.escInt, _), (.csi, _): state = .normal; again = true
                default: break
                }
            }
        }
        if pendingCR { out.append("\n") }
        return out
    }
}
