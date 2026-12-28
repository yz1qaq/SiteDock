import Foundation

extension ScannerDirectory {
    func pageTitle(fallback: String?) -> String {
        for file in ["index.html", "index.htm", "web/index.html", "public/index.html", "frontend/index.html",
                     "client/index.html", "web/admin/index.html", "site/index.html", "static/index.html", "templates/index.html"] {
            if let title = text(file).capture(#"(?is)<title\b[^>]*>([^<]{1,512})</title\s*>"#),
               let clean = Self.cleanTitle(title) { return clean }
        }
        for file in ["app/layout.tsx", "app/layout.jsx", "src/app/layout.tsx", "src/app/layout.jsx",
                     "src/consts.ts", "src/config/site.ts"] {
            if let title = text(file).capture(#"(?m)\b(?:SITE_TITLE\s*=|title\s*:)\s*["']([^"'\n]{1,180})["']"#),
               let clean = Self.cleanTitle(title) { return clean }
        }
        if let fallback, let value = Self.cleanTitle(fallback) { return value }
        let folder = (path as NSString).lastPathComponent
        if ["frontend", "client", "web", "admin", "app", "ui", "backend"].contains(folder.lowercased()) {
            let parent = (path as NSString).deletingLastPathComponent
            let source = (parent as NSString).lastPathComponent
            if !source.isEmpty && parent != NSHomeDirectory() { return source + " · " + folder }
        }
        return folder
    }

    private static func cleanTitle(_ value: String) -> String? {
        guard !value.contains("{{"), !value.contains("<%"), !value.contains("$" + "{") else { return nil }
        var clean = value
        for (entity, replacement) in ["&nbsp;": " ", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&apos;": "'", "&middot;": "·"] {
            clean = clean.replacingOccurrences(of: entity, with: replacement)
        }
        if let regex = try? NSRegularExpression(pattern: #"&#(x[0-9a-fA-F]+|[0-9]+);"#) {
            for result in regex.matches(in: clean, range: NSRange(clean.startIndex..., in: clean)).reversed() {
                guard let range = Range(result.range, in: clean), let group = Range(result.range(at: 1), in: clean) else { continue }
                let number = clean[group]
                let hex = number.hasPrefix("x")
                guard let code = UInt32(number.dropFirst(hex ? 1 : 0), radix: hex ? 16 : 10), let scalar = Unicode.Scalar(code) else { continue }
                clean.replaceSubrange(range, with: String(scalar))
            }
        }
        clean = clean.replacingOccurrences(of: "&amp;", with: "&").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        clean = clean.components(separatedBy: .controlCharacters).joined()
        let defaults = ["react app", "document", "create next app", "next.js", "astro", "vue app", "web", "frontend", "client", "admin", "app"]
        guard !clean.isEmpty, !defaults.contains(clean.lowercased()),
              !clean.matches(#"(?i)^(?:vite(?:\s*\+.*| app)?|\{.+\}|%[^%]+%|\[object Object\])$"#) else { return nil }
        return String(clean.prefix(100))
    }
}

extension String {
    func matches(_ pattern: String) -> Bool { range(of: pattern, options: .regularExpression) != nil }

    func capture(_ pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: self, range: NSRange(startIndex..., in: self)),
              match.numberOfRanges > 1, let result = Range(match.range(at: 1), in: self) else { return nil }
        return String(self[result])
    }

    func detectedPort(_ pattern: String) -> Int? {
        guard let text = capture(pattern), let value = Int(text), (1...65535).contains(value) else { return nil }
        return value
    }

    var isDetachedLaunch: Bool {
        matches(#"(?im)(?:\b(?:pm2|nohup|disown|launchctl|daemonize|forever)\b|(?:^|[^&>])&(?![&>0-9])|\b(?:podman|docker)\b[^\n]*?\s(?:-d|--detach)(?:\s|$))"#)
    }
}
