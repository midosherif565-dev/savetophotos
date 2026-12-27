import Foundation
import UniformTypeIdentifiers

public enum MediaKind: String, Codable {
    case image
    case video
    case audio
    case unknown
}

public struct MediaFile {
    public let url: URL
    public let kind: MediaKind
    public let byteSize: Int64
    public let sniff: String
    public let contentType: String?

    public var isUsable: Bool { kind != .unknown && byteSize > 0 }
}

public enum MediaInspector {
    public static func sniff(url: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "unreadable" }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 16)) ?? Data()
        return describe(head)
    }

    public static func describe(_ data: Data) -> String {
        let bytes = [UInt8](data.prefix(16))
        guard bytes.count >= 4 else { return "too short (\(bytes.count) bytes)" }
        if bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF { return "jpeg" }
        if bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47 { return "png" }
        if bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46 { return "gif" }
        if bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46, bytes.count >= 12,
           bytes[8] == 0x57, bytes[9] == 0x45, bytes[10] == 0x42, bytes[11] == 0x50 { return "webp" }
        if bytes.count >= 12, bytes[4] == 0x66, bytes[5] == 0x74, bytes[6] == 0x79, bytes[7] == 0x70 {
            let brand = (String(bytes: bytes[8..<12], encoding: .ascii) ?? "").trimmingCharacters(in: .whitespaces)
            switch brand {
            case "avif", "avis": return "avif"
            case "heic", "heix", "hevc", "hevx": return "heic"
            case "mif1", "msf1": return "heif"
            case "qt": return "mov"
            default: return "mp4 (\(brand))"
            }
        }
        if bytes[0] == 0x1A, bytes[1] == 0x45, bytes[2] == 0xDF, bytes[3] == 0xA3 { return "webm/mkv" }
        if let text = String(bytes: bytes, encoding: .ascii), text.hasPrefix("<") { return "html/text" }
        return "unknown (\(bytes.prefix(4).map { String(format: "%02X", $0) }.joined()))"
    }

    public static func inspect(url: URL, contentType: String?) -> MediaFile {
        let attributes = (try? FileManager.default.attributesOfItem(atPath: url.path)) ?? [:]
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let sniff = sniff(url: url)
        let kind = kind(forSniff: sniff, contentType: contentType)
        return MediaFile(url: url, kind: kind, byteSize: size, sniff: sniff, contentType: contentType)
    }

    public static func kind(forSniff sniff: String, contentType: String?) -> MediaKind {
        switch sniff {
        case "jpeg", "png", "gif", "webp", "heic", "heif", "avif": return .image
        case "mov": return .video
        default: break
        }
        if sniff.hasPrefix("mp4") || sniff.hasPrefix("webm") { return .video }
        if let type = contentType?.lowercased() {
            if type.contains("video") { return .video }
            if type.contains("image") { return .image }
        }
        return .unknown
    }

    public static func fileExtension(for sniff: String, kind: MediaKind) -> String {
        switch sniff {
        case "jpeg": return "jpg"
        case "png": return "png"
        case "gif": return "gif"
        case "webp": return "webp"
        case "heic": return "heic"
        case "heif": return "heic"
        case "avif": return "avif"
        case "mov": return "mov"
        case "webm/mkv": return "webm"
        default: return kind == .video ? "mp4" : "jpg"
        }
    }
}
