import Foundation
import Darwin
#if canImport(UIKit)
import UIKit
#endif

public struct RunEvent: Codable {
    public let at: Date
    public let stage: String
    public let detail: String
    public let isError: Bool

    public init(stage: String, detail: String, isError: Bool = false) {
        self.at = Date()
        self.stage = stage
        self.detail = detail
        self.isError = isError
    }
}

public struct RunRecord: Codable {
    public let startedAt: Date
    public let finishedAt: Date?
    public let link: String
    public let ok: Bool
    public let summary: String
    public let context: [String: String]
    public let events: [RunEvent]

    public init(startedAt: Date, finishedAt: Date?, link: String, ok: Bool, summary: String, context: [String: String], events: [RunEvent]) {
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.link = link
        self.ok = ok
        self.summary = summary
        self.context = context
        self.events = events
    }
}

/// One process's run log. Never shared between processes: no App Group is used
/// anywhere, so the app and the extension each keep their own.
public final class RunLog {
    public static let shared = RunLog()

    private let lock = NSLock()
    private var events: [RunEvent] = []
    private var context: [String: String] = [:]
    private var startedAt = Date()
    private var link = ""

    private init() {}

    public func begin(link: String, context: [String: String]) {
        lock.lock(); defer { lock.unlock() }
        self.events.removeAll()
        self.context = context
        self.startedAt = Date()
        self.link = LinkIntake.shortLink(link)
    }

    public func add(_ stage: String, _ detail: String, isError: Bool = false) {
        lock.lock(); defer { lock.unlock() }
        events.append(RunEvent(stage: stage, detail: detail, isError: isError))
        if events.count > 300 { events.removeFirst(events.count - 300) }
    }

    public func snapshot() -> (startedAt: Date, link: String, context: [String: String], events: [RunEvent]) {
        lock.lock(); defer { lock.unlock() }
        return (startedAt, link, context, events)
    }

    public var firstError: RunEvent? {
        lock.lock(); defer { lock.unlock() }
        return events.first(where: { $0.isError })
    }

    public func record(ok: Bool, summary: String) -> RunRecord {
        let snap = snapshot()
        return RunRecord(startedAt: snap.startedAt, finishedAt: Date(), link: snap.link, ok: ok, summary: summary, context: snap.context, events: snap.events)
    }

    public func plainText(ok: Bool, summary: String) -> String {
        RunStore.format(record(ok: ok, summary: summary))
    }
}

public enum RunStore {
    public static let fileName = "last-run.json"
    public static let textFileName = "last-run.txt"

    public static func directory() -> URL? {
        if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            return docs
        }
        return nil
    }

    public static func save(_ record: RunRecord) {
        guard let dir = directory() else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(record) {
            let url = dir.appendingPathComponent(fileName)
            try? data.write(to: url, options: .atomic)
            excludeFromBackup(url)
        }
        if let text = format(record).data(using: .utf8) {
            let url = dir.appendingPathComponent(textFileName)
            try? text.write(to: url, options: .atomic)
            excludeFromBackup(url)
        }
    }

    public static func clear() {
        guard let dir = directory() else { return }
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(fileName))
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(textFileName))
    }

    private static func excludeFromBackup(_ url: URL) {
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
    }

    public static func load() -> RunRecord? {
        guard let dir = directory() else { return nil }
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(fileName)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(RunRecord.self, from: data)
    }

    public static func format(_ record: RunRecord) -> String {
        var out = "SaveToPhotos report\n"
        out += "version \(record.context["version"] ?? "?") (\(record.context["build"] ?? "?"))  process \(record.context["process"] ?? "?")\n"
        out += "bundle \(record.context["bundle"] ?? "?")\n"
        if let ios = record.context["ios"] { out += "ios \(ios)\n" }
        out += "link \(record.link)\n"
        out += "result \(record.ok ? "OK" : "FAILED") - \(record.summary)\n"
        let keys = record.context.keys.sorted()
        for key in keys where ["version", "build", "process", "bundle", "ios"].contains(key) == false {
            out += "\(key): \(record.context[key] ?? "")\n"
        }
        out += "--- stages ---\n"
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        for event in record.events {
            out += "[\(formatter.string(from: event.at))] \(event.isError ? "!" : "-") \(event.stage): \(event.detail)\n"
        }
        return out
    }
}

public enum EnvironmentProbe {
    public static let appGroupID = "group.com.mohamed.savetophotos"

    public static var isExtension: Bool {
        Bundle.main.bundlePath.hasSuffix(".appex")
    }

    /// UIDevice.model is always "iPhone"; the hardware identifier is the useful one.
    public static func machine() -> String {
        var info = utsname()
        uname(&info)
        let mirror = Mirror(reflecting: info.machine)
        var result = ""
        for child in mirror.children {
            if let value = child.value as? Int8, value != 0 {
                result.append(Character(UnicodeScalar(UInt8(value))))
            }
        }
        return result.isEmpty ? "unknown" : result
    }

    public static func summary() -> [String: String] {
        var out: [String: String] = [:]
        let main = Bundle.main
        out["process"] = isExtension ? "extension" : "app"
        out["bundle"] = main.bundleIdentifier ?? "?"
        out["version"] = (main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "?"
        out["build"] = (main.infoDictionary?["CFBundleVersion"] as? String) ?? "?"
        #if canImport(UIKit)
        out["ios"] = UIDevice.current.systemVersion
        #endif
        out["machine"] = machine()
        if let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) {
            out["app_group"] = "available: \(groupURL.lastPathComponent)"
        } else {
            out["app_group"] = "unavailable (free signing strips it; the app does not need it)"
        }
        return out
    }
}

public enum DocumentsDirectory {
    public static func url() -> URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    }

    public static func subdirectory(_ name: String) -> URL? {
        guard let base = url() else { return nil }
        let dir = base.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static func workDirectory() -> URL? {
        guard let dir = subdirectory("Work") else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = dir
        try? mutable.setResourceValues(values)
        return dir
    }

    public static func purgeWorkDirectory() {
        guard let dir = subdirectory("Work") else { return }
        let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for item in items { try? FileManager.default.removeItem(at: item) }
    }
}
