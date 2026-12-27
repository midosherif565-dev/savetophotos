import Foundation

public struct MediaCandidate {
    public let url: URL
    public let kind: MediaKind
    public let source: String
    public let note: String

    public init(url: URL, kind: MediaKind, source: String, note: String = "") {
        self.url = url
        self.kind = kind
        self.source = source
        self.note = note
    }
}

public enum HTMLScan {
    public static func attributes(in tag: String) -> [String: String] {
        var out: [String: String] = [:]
        let pattern = "([A-Za-z_:][-A-Za-z0-9_:.]*)\\s*=\\s*(\"([^\"]*)\"|'([^']*)')"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return out }
        let range = NSRange(tag.startIndex..<tag.endIndex, in: tag)
        for match in regex.matches(in: tag, options: [], range: range) {
            guard let nameRange = Range(match.range(at: 1), in: tag) else { continue }
            let name = String(tag[nameRange]).lowercased()
            var value = ""
            if match.range(at: 3).location != NSNotFound, let r = Range(match.range(at: 3), in: tag) { value = String(tag[r]) }
            else if match.range(at: 4).location != NSNotFound, let r = Range(match.range(at: 4), in: tag) { value = String(tag[r]) }
            out[name] = decodeEntities(value)
        }
        return out
    }

    public static func tags(_ name: String, in html: String) -> [[String: String]] {
        var out: [[String: String]] = []
        let pattern = "<\(name)\\b[^>]*>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return out }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        for match in regex.matches(in: html, options: [], range: range) {
            guard let r = Range(match.range, in: html) else { continue }
            out.append(attributes(in: String(html[r])))
        }
        return out
    }

    public static func metaMap(_ html: String) -> [String: String] {
        var out: [String: String] = [:]
        for tag in tags("meta", in: html) {
            let key = (tag["property"] ?? tag["name"] ?? tag["itemprop"] ?? "").lowercased()
            guard key.isEmpty == false, let content = tag["content"], content.isEmpty == false else { continue }
            if out[key] == nil { out[key] = content }
        }
        return out
    }

    public static func decodeEntities(_ text: String) -> String {
        var out = text
        let map = ["&amp;": "&", "&quot;": "\"", "&#39;": "'", "&#x27;": "'", "&lt;": "<", "&gt;": ">", "&nbsp;": " "]
        for (key, value) in map { out = out.replacingOccurrences(of: key, with: value) }
        return out
    }

    public static func unescapeJSON(_ text: String) -> String {
        var out = text
            .replacingOccurrences(of: "\\/", with: "/")
            .replacingOccurrences(of: "\\u0026", with: "&")
            .replacingOccurrences(of: "\\u003D", with: "=")
            .replacingOccurrences(of: "\\u003d", with: "=")
            .replacingOccurrences(of: "\\u0025", with: "%")
            .replacingOccurrences(of: "\\u003F", with: "?")
        out = out.replacingOccurrences(of: "\\\"", with: "\"")
        return decodeEntities(out)
    }

    public static func jsonValues(_ html: String, keys: [String]) -> [String] {
        var out: [String] = []
        for key in keys {
            let pattern = "\"\(key)\"\\s*:\\s*\"([^\"]+)\""
            guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { continue }
            let range = NSRange(html.startIndex..<html.endIndex, in: html)
            for match in regex.matches(in: html, options: [], range: range) {
                guard let r = Range(match.range(at: 1), in: html) else { continue }
                out.append(unescapeJSON(String(html[r])))
            }
        }
        return out
    }
}

public enum SwiftExtractor {
    public static func candidates(for link: URL, log: RunLog) async -> [MediaCandidate] {
        let host = LinkIntake.host(link)
        if host.contains("youtube") || host == "youtu.be" {
            let youtube = await youtubeCandidates(link, log: log)
            if youtube.isEmpty == false { return youtube }
            log.add("extract", "youtube page gave no playable stream", isError: true)
        }
        var found: [MediaCandidate] = []
        var html = ""
        var pageStatus = 0
        for agent in [Downloader.mobileUA, Downloader.desktopUA] {
            do {
                let result = try await Downloader.text(link, userAgent: agent)
                pageStatus = result.status
                html = result.body
                log.add("page", "HTTP \(result.status), \(html.count) chars, UA \(agent.contains("iPhone") ? "mobile" : "desktop")")
                if html.count > 400 { break }
            } catch {
                log.add("page", "fetch failed: \(error)", isError: true)
            }
        }
        if pageStatus >= 400 { log.add("page", "page returned HTTP \(pageStatus)", isError: true) }

        let meta = HTMLScan.metaMap(html)
        let videoKeys = ["og:video:secure_url", "og:video:url", "og:video", "twitter:player:stream"]
        let imageKeys = ["og:image:secure_url", "og:image", "twitter:image", "twitter:image:src", "image"]
        for key in videoKeys {
            if let value = meta[key], let url = URL(string: value) {
                found.append(MediaCandidate(url: url, kind: .video, source: "meta \(key)"))
            }
        }
        for key in imageKeys {
            if let value = meta[key], let url = URL(string: value) {
                found.append(MediaCandidate(url: upgradeImage(url, host: LinkIntake.host(link)), kind: .image, source: "meta \(key)"))
            }
        }
        for value in HTMLScan.jsonValues(html, keys: ["contentUrl", "video_url", "playAddr", "downloadAddr", "hd_src", "sd_src", "display_url", "url"]) {
            guard let url = URL(string: value), let scheme = url.scheme?.lowercased(), scheme.hasPrefix("http") else { continue }
            let kind = MediaInspector.kind(forSniff: sniffFromPath(url), contentType: nil)
            if kind == .unknown { continue }
            found.append(MediaCandidate(url: url, kind: kind, source: "embedded json"))
        }
        for tag in HTMLScan.tags("video", in: html) {
            if let value = tag["src"], let url = URL(string: value) {
                found.append(MediaCandidate(url: url, kind: .video, source: "<video src>"))
            }
        }
        for tag in HTMLScan.tags("source", in: html) {
            if let value = tag["src"], let url = URL(string: value) {
                found.append(MediaCandidate(url: url, kind: .video, source: "<source src>"))
            }
        }
        if let ogTitle = meta["og:title"] { log.add("page", "title: \(ogTitle.prefix(80))") }

        var seen = Set<String>()
        var unique: [MediaCandidate] = []
        for candidate in found where seen.insert(candidate.url.absoluteString).inserted {
            unique.append(candidate)
        }
        func rank(_ candidate: MediaCandidate) -> Int {
            switch candidate.url.pathExtension.lowercased() {
            case "mp4", "m4a", "m4v": return 0
            case "mov": return 1
            case "webm", "mkv": return 3
            default: return 2
            }
        }
        let ordered = unique.sorted { left, right in
            if left.kind != right.kind { return left.kind == .video }
            if rank(left) != rank(right) { return rank(left) < rank(right) }
            return left.url.absoluteString.count > right.url.absoluteString.count
        }
        log.add("extract", "swift extractor found \(ordered.count) candidate(s)")
        return ordered
    }

    private static func sniffFromPath(_ url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "mp4", "m4v": return "mp4 (isom)"
        case "mov": return "mov"
        case "webm": return "webm/mkv"
        case "jpg", "jpeg": return "jpeg"
        case "png": return "png"
        case "gif": return "gif"
        case "webp": return "webp"
        case "heic": return "heic"
        default: return ""
        }
    }

    private static func upgradeImage(_ url: URL, host: String) -> URL {
        guard host.contains("pinimg") || host.contains("pinterest") else { return url }
        var text = url.absoluteString
        for size in ["236x", "474x", "564x", "736x", "1200x"] {
            text = text.replacingOccurrences(of: "/\(size)/", with: "/originals/")
        }
        return URL(string: text) ?? url
    }

    // MARK: - YouTube without Python

    static func youtubeID(_ url: URL) -> String? {
        let host = LinkIntake.host(url)
        if host == "youtu.be" {
            return url.pathComponents.dropFirst().first
        }
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let value = components.queryItems?.first(where: { $0.name == "v" })?.value,
           value.isEmpty == false {
            return value
        }
        let parts = url.pathComponents.filter { $0 != "/" }
        if let index = parts.firstIndex(where: { ["shorts", "embed", "live"].contains($0) }), index + 1 < parts.count {
            return parts[index + 1]
        }
        return nil
    }

    /// Pulls the balanced JSON object that follows a marker. Braces inside
    /// strings do not count, which is what breaks naive regex parsing of the
    /// player response.
    static func jsonObject(after marker: String, in text: String) -> [String: Any]? {
        guard let markerRange = text.range(of: marker),
              let start = text.range(of: "{", range: markerRange.upperBound..<text.endIndex) else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        var index = start.lowerBound
        while index < text.endIndex {
            let character = text[index]
            if inString {
                if escaped { escaped = false }
                else if character == "\\" { escaped = true }
                else if character == "\"" { inString = false }
            } else {
                if character == "\"" { inString = true }
                else if character == "{" { depth += 1 }
                else if character == "}" {
                    depth -= 1
                    if depth == 0 {
                        let slice = String(text[start.lowerBound...index])
                        guard let data = slice.data(using: .utf8),
                              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
                        return object
                    }
                }
            }
            index = text.index(after: index)
        }
        return nil
    }

    static func youtubeCandidates(_ url: URL, log: RunLog) async -> [MediaCandidate] {
        guard let id = youtubeID(url), id.count > 5 else {
            log.add("youtube", "could not read a video id from the link", isError: true)
            return []
        }
        guard let watch = URL(string: "https://www.youtube.com/watch?v=\(id)&bpctr=9999999999&has_verified=1") else {
            log.add("youtube", "could not build the watch url", isError: true)
            return []
        }
        guard let page = try? await Downloader.text(watch, userAgent: Downloader.desktopUA) else {
            log.add("youtube", "page fetch failed", isError: true)
            return []
        }
        log.add("youtube", "page HTTP \(page.status), \(page.body.count) chars, id \(id)")
        guard let player = jsonObject(after: "ytInitialPlayerResponse", in: page.body) else {
            log.add("youtube", "no ytInitialPlayerResponse in the page (consent wall or block)", isError: true)
            return []
        }
        if let status = player["playabilityStatus"] as? [String: Any],
           let reason = status["reason"] as? String {
            log.add("youtube", "playability: \(status["status"] as? String ?? "?") \(reason)")
        }
        guard let streaming = player["streamingData"] as? [String: Any] else {
            log.add("youtube", "player response had no streamingData", isError: true)
            return []
        }
        let progressive = (streaming["formats"] as? [[String: Any]]) ?? []
        var bestProgressive: (height: Int, url: URL)?
        for format in progressive {
            guard let raw = format["url"] as? String, let link = URL(string: raw) else { continue }
            let height = (format["height"] as? Int) ?? 0
            if bestProgressive == nil || height > bestProgressive!.height {
                bestProgressive = (height, link)
            }
        }
        if let best = bestProgressive {
            log.add("youtube", "progressive mp4 \(best.height)p with sound")
            return [MediaCandidate(url: best.url, kind: .video, source: "youtube progressive \(best.height)p")]
        }
        let adaptive = (streaming["adaptiveFormats"] as? [[String: Any]]) ?? []
        var bestAdaptive: (height: Int, url: URL)?
        for format in adaptive {
            let mime = (format["mimeType"] as? String) ?? ""
            guard mime.contains("video/mp4"), let raw = format["url"] as? String, let link = URL(string: raw) else { continue }
            let height = (format["height"] as? Int) ?? 0
            if bestAdaptive == nil || height > bestAdaptive!.height {
                bestAdaptive = (height, link)
            }
        }
        if let best = bestAdaptive {
            log.add("youtube", "adaptive video only \(best.height)p - no sound without the engine", isError: true)
            return [MediaCandidate(url: best.url, kind: .video, source: "youtube adaptive \(best.height)p (silent)")]
        }
        return []
    }
}
