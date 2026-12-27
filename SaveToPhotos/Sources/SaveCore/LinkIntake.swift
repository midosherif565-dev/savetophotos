import Foundation

public struct SharedLink {
    public let url: URL
    public let raw: String
    public let source: String
}

public enum LinkIntake {
    /// Only a pasteboard line that starts with this is treated as a handoff from
    /// the share extension. Anything else he copied elsewhere is never auto-run.
    public static let pasteboardMarker = "STP1|"

    private static let regex = try! NSRegularExpression(pattern: "https?://[^\\s<>\"'\\\\]+", options: [.caseInsensitive])

    public static func firstURL(in text: String) -> URL? {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              let matchRange = Range(match.range, in: text) else { return nil }
        var candidate = String(text[matchRange])
        while let last = candidate.last, ".,;:)]}\u{3000}،؛؟".contains(last) {
            candidate.removeLast()
        }
        guard let url = URL(string: candidate), let scheme = url.scheme?.lowercased(), scheme.hasPrefix("http") else { return nil }
        return normalize(url)
    }

    public static func normalize(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        if components.scheme?.lowercased() == "http" { components.scheme = "https" }
        let junk: Set<String> = ["utm_source", "utm_medium", "utm_campaign", "utm_term", "utm_content",
                                 "igshid", "igsh", "fbclid", "gclid", "si", "feature", "ref", "ref_src",
                                 "_r", "_t", "is_from_webapp", "sender_device", "web_id"]
        if let items = components.queryItems {
            let kept = items.filter { junk.contains($0.name.lowercased()) == false }
            components.queryItems = kept.isEmpty ? nil : kept
        }
        return components.url ?? url
    }

    /// What gets stored in the run record: host plus a short path, never the
    /// query, so a saved report does not carry the full link around forever.
    public static func shortLink(_ text: String) -> String {
        guard let url = URL(string: text), let host = url.host else { return String(text.prefix(50)) }
        let path = url.path
        let trimmed = path.count > 24 ? String(path.prefix(24)) + "…" : path
        return "\(url.scheme ?? "https")://\(host)\(trimmed)"
    }

    public static func host(_ url: URL) -> String {
        (url.host ?? "").lowercased().replacingOccurrences(of: "www.", with: "")
    }

    /// Snapchat has no working extraction path in this build. Detect it early so
    /// the app can say that specific thing instead of a generic failure.
    public static func isUnsupported(_ url: URL) -> String? {
        let host = host(url)
        if host.contains("snapchat.com") { return "Snapchat" }
        return nil
    }
}
