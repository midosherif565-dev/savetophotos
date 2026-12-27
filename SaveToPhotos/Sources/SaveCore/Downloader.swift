import Foundation

public struct FetchResult {
    public let status: Int
    public let finalURL: URL
    public let contentType: String?
    public let byteCount: Int64
    public let fileURL: URL
}

public enum FetchFailure: Error, CustomStringConvertible {
    case transport(String)
    case badStatus(Int)
    case empty(String)
    case io(String)

    public var description: String {
        switch self {
        case .transport(let detail): return "network: \(detail)"
        case .badStatus(let code): return "HTTP \(code)"
        case .empty(let detail): return "empty response: \(detail)"
        case .io(let detail): return "file error: \(detail)"
        }
    }
}

public enum Downloader {
    public static let mobileUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Mobile/15E148 Safari/604.1"
    public static let desktopUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0 Safari/537.36"

    public static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 1800
        configuration.waitsForConnectivity = false
        configuration.httpAdditionalHeaders = ["Accept-Language": "en-US,en;q=0.9"]
        return URLSession(configuration: configuration)
    }

    public static func text(_ url: URL, userAgent: String = mobileUA, limit: Int = 6_000_000) async throws -> (status: Int, body: String, finalURL: URL) {
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml,application/json;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session().data(for: request)
            guard let http = response as? HTTPURLResponse else { throw FetchFailure.transport("no HTTP response") }
            let body = String(data: data.prefix(limit), encoding: .utf8) ?? String(data: data.prefix(limit), encoding: .isoLatin1) ?? ""
            return (http.statusCode, body, http.url ?? url)
        } catch let failure as FetchFailure {
            throw failure
        } catch {
            throw FetchFailure.transport(error.localizedDescription)
        }
    }

    public static func file(_ url: URL, destination: URL, headers: [String: String] = [:], userAgent: String = mobileUA) async throws -> FetchResult {
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        let tempURL: URL
        let response: URLResponse
        do {
            (tempURL, response) = try await session().download(for: request)
        } catch {
            throw FetchFailure.transport(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw FetchFailure.transport("no HTTP response") }
        guard (200..<300).contains(http.statusCode) else {
            try? FileManager.default.removeItem(at: tempURL)
            throw FetchFailure.badStatus(http.statusCode)
        }
        do {
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: tempURL, to: destination)
        } catch {
            throw FetchFailure.io(error.localizedDescription)
        }
        let attributes = (try? FileManager.default.attributesOfItem(atPath: destination.path)) ?? [:]
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        if size <= 0 { throw FetchFailure.empty("0 bytes") }
        return FetchResult(status: http.statusCode, finalURL: http.url ?? url,
                           contentType: http.value(forHTTPHeaderField: "Content-Type"),
                           byteCount: size, fileURL: destination)
    }
}
