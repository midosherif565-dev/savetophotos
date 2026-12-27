import Foundation
import Photos
import UIKit
import AVFoundation

public enum PhotoAccess: String {
    case notDetermined
    case restricted
    case denied
    case authorized
    case limited
    case unknown

    public static func from(_ status: PHAuthorizationStatus) -> PhotoAccess {
        switch status {
        case .notDetermined: return .notDetermined
        case .restricted: return .restricted
        case .denied: return .denied
        case .authorized: return .authorized
        case .limited: return .limited
        @unknown default: return .unknown
        }
    }

    public var canAdd: Bool { self == .authorized || self == .limited }

    /// This app only ever asks for add-only access, so the wording says that
    /// instead of claiming full access it does not have.
    public var arabic: String {
        switch self {
        case .notDetermined: return "لسه مش مسموح ولا مرفوض (هيسألك)"
        case .restricted: return "ممنوع من إعدادات الجهاز"
        case .denied: return "مرفوض — التطبيق مش مسموح له يضيف صور"
        case .authorized: return "مسموح بإضافة صور (Add Only)"
        case .limited: return "مسموح بشكل محدود (Limited)"
        case .unknown: return "حالة غريبة"
        }
    }
}

public struct SaveOutcome {
    public let ok: Bool
    public let identifier: String?
    public let errorDomain: String?
    public let errorCode: Int?
    public let message: String
    public let savedPath: String
    public let attempts: [String]

    public var shortError: String {
        if ok { return "تم الحفظ" }
        var parts: [String] = []
        if let domain = errorDomain { parts.append(domain) }
        if let code = errorCode { parts.append("code \(code)") }
        if parts.isEmpty { return message }
        return "\(parts.joined(separator: " ")) — \(message)"
    }
}

public enum PhotoLibraryBridge {
    public static func addOnlyStatus() -> PhotoAccess {
        PhotoAccess.from(PHPhotoLibrary.authorizationStatus(for: .addOnly))
    }

    public static func readWriteStatus() -> PhotoAccess {
        PhotoAccess.from(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    public static func requestAddOnly() async -> PhotoAccess {
        await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                continuation.resume(returning: PhotoAccess.from(status))
            }
        }
    }

    public static func save(fileURL: URL, isVideo: Bool, displayName: String? = nil) async -> SaveOutcome {
        final class Box { var identifier: String? }
        let box = Box()
        var domain: String?
        var code: Int?
        var text = "PhotoKit reported success"
        var success = false

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.shouldMoveFile = false
                options.originalFilename = displayName ?? fileURL.lastPathComponent
                request.addResource(with: isVideo ? .video : .photo, fileURL: fileURL, options: options)
                box.identifier = request.placeholderForCreatedAsset?.localIdentifier
            }, completionHandler: { didSave, error in
                success = didSave
                if let error = error as NSError? {
                    domain = error.domain
                    code = error.code
                    text = error.localizedDescription
                }
                continuation.resume()
            })
        }

        return SaveOutcome(ok: success && (domain == nil),
                           identifier: box.identifier,
                           errorDomain: domain,
                           errorCode: code,
                           message: text,
                           savedPath: fileURL.path,
                           attempts: [])
    }

    /// With add-only access iOS does not let the app read the library back, so a
    /// save can be reported as success but never confirmed. That limitation is
    /// stated rather than papered over.
    public static func verify(identifier: String?) -> String {
        guard let identifier = identifier, identifier.isEmpty == false else { return "no asset id returned" }
        guard readWriteStatus() == .authorized else { return "not verifiable (add-only access)" }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil)
        return assets.count > 0 ? "found in library" : "NOT found in library"
    }
}

public enum Transcode {
    /// A re-encode for the retry, without destroying what made the file valid:
    /// animated GIFs keep their frames, PNG keeps its alpha, everything else
    /// goes to JPEG.
    public static func imageForRetry(source: URL, destination: URL, sniff: String) -> Bool {
        switch sniff {
        case "gif":
            try? FileManager.default.removeItem(at: destination)
            return (try? FileManager.default.copyItem(at: source, to: destination)) != nil
        case "png":
            guard let data = try? Data(contentsOf: source), let image = UIImage(data: data), let png = image.pngData() else { return false }
            return (try? png.write(to: destination, options: .atomic)) != nil
        default:
            guard let data = try? Data(contentsOf: source), let image = UIImage(data: data), let jpeg = image.jpegData(compressionQuality: 0.95) else { return false }
            return (try? jpeg.write(to: destination, options: .atomic)) != nil
        }
    }

    /// Returns the file it actually produced: the exporter refuses a container
    /// that does not match the destination extension, so a mov fallback is
    /// written with a mov name instead of pretending to be mp4.
    public static func videoToMP4(_ source: URL, destination: URL) async -> URL? {
        let asset = AVURLAsset(url: source)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else { return nil }
        let fileType: AVFileType = session.supportedFileTypes.contains(.mp4) ? .mp4 : .mov
        guard session.supportedFileTypes.contains(fileType) else { return nil }
        let actual: URL
        if fileType == .mp4 {
            actual = destination.deletingPathExtension().appendingPathExtension("mp4")
        } else {
            actual = destination.deletingPathExtension().appendingPathExtension("mov")
        }
        try? FileManager.default.removeItem(at: actual)
        session.outputURL = actual
        session.outputFileType = fileType
        session.shouldOptimizeForNetworkUse = true
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously { continuation.resume() }
        }
        guard session.status == .completed else { return nil }
        let attributes = (try? FileManager.default.attributesOfItem(atPath: actual.path)) ?? [:]
        guard ((attributes[.size] as? NSNumber)?.int64Value ?? 0) > 0 else { return nil }
        return actual
    }
}

public enum SavePath {
    public static func save(file: MediaFile, log: RunLog) async -> SaveOutcome {
        if file.kind == .video, file.sniff.hasPrefix("webm") {
            let message = "الملف webm/VP9 ومش بيتحول على الجهاز — النسخة دي مش بتقدر تحفظه."
            log.add("save", "refused webm before touching PhotoKit", isError: true)
            return SaveOutcome(ok: false, identifier: nil, errorDomain: "UnsupportedFormat", errorCode: nil,
                               message: message, savedPath: file.url.path, attempts: ["refused: webm"])
        }

        let access = PhotoLibraryBridge.addOnlyStatus()
        log.add("photos", "permission before save: \(access.rawValue)")
        if access == .notDetermined {
            let granted = await PhotoLibraryBridge.requestAddOnly()
            log.add("photos", "permission after prompt: \(granted.rawValue)")
            if granted.canAdd == false {
                return SaveOutcome(ok: false, identifier: nil, errorDomain: "Permission", errorCode: nil,
                                   message: "صلاحية الصور مقفولة. افتح الإعدادات واسمح لـSaveToPhotos يضيف صور.",
                                   savedPath: file.url.path, attempts: [])
            }
        } else if access.canAdd == false {
            return SaveOutcome(ok: false, identifier: nil, errorDomain: "Permission", errorCode: nil,
                               message: "صلاحية الصور مقفولة. افتح الإعدادات واسمح لـSaveToPhotos يضيف صور.",
                               savedPath: file.url.path, attempts: [])
        }

        var attempts: [String] = []
        let first = await PhotoLibraryBridge.save(fileURL: file.url, isVideo: file.kind == .video)
        attempts.append("direct: \(first.ok ? "ok" : first.shortError)")
        log.add("save", "direct attempt: \(first.ok ? "ok" : first.shortError)", isError: first.ok == false)

        if first.ok {
            log.add("verify", PhotoLibraryBridge.verify(identifier: first.identifier))
            return SaveOutcome(ok: true, identifier: first.identifier, errorDomain: nil, errorCode: nil,
                               message: "saved", savedPath: file.url.path, attempts: attempts)
        }

        guard let work = DocumentsDirectory.workDirectory() else {
            return SaveOutcome(ok: false, identifier: nil, errorDomain: first.errorDomain, errorCode: first.errorCode,
                               message: first.message, savedPath: file.url.path, attempts: attempts)
        }

        if file.sniff == "gif" {
            log.add("save", "gif rejected; a byte copy cannot fix it", isError: true)
            return SaveOutcome(ok: false, identifier: nil, errorDomain: first.errorDomain, errorCode: first.errorCode,
                               message: "gif rejected by Photos; this build cannot convert it without losing the animation",
                               savedPath: file.url.path, attempts: attempts)
        }

        let base = file.url.deletingPathExtension().lastPathComponent
        var retryURL: URL
        if file.kind == .video {
            let requested = work.appendingPathComponent("\(base)-retry.mp4")
            guard let produced = await Transcode.videoToMP4(file.url, destination: requested) else {
                attempts.append("re-encode video: failed")
                log.add("transcode", "video re-encode: failed", isError: true)
                return SaveOutcome(ok: false, identifier: nil, errorDomain: first.errorDomain, errorCode: first.errorCode,
                                   message: first.message, savedPath: file.url.path, attempts: attempts)
            }
            retryURL = produced
            attempts.append("re-encode video: ok")
            log.add("transcode", "video re-encode: ok -> \(produced.lastPathComponent)")
        } else {
            let extensionName: String
            switch file.sniff {
            case "gif": extensionName = "gif"
            case "png": extensionName = "png"
            default: extensionName = "jpg"
            }
            retryURL = work.appendingPathComponent("\(base)-retry.\(extensionName)")
            let ok = Transcode.imageForRetry(source: file.url, destination: retryURL, sniff: file.sniff)
            attempts.append("re-encode image: \(ok ? "ok" : "failed")")
            log.add("transcode", "image re-encode: \(ok ? "ok" : "failed")", isError: ok == false)
            if ok == false {
                return SaveOutcome(ok: false, identifier: nil, errorDomain: first.errorDomain, errorCode: first.errorCode,
                                   message: first.message, savedPath: file.url.path, attempts: attempts)
            }
        }

        let retried = MediaInspector.inspect(url: retryURL, contentType: nil)
        let second = await PhotoLibraryBridge.save(fileURL: retryURL,
                                                   isVideo: retried.kind == .video,
                                                   displayName: retryURL.lastPathComponent.replacingOccurrences(of: "-retry", with: ""))
        attempts.append("after re-encode: \(second.ok ? "ok" : second.shortError)")
        log.add("save", "after re-encode: \(second.ok ? "ok" : second.shortError)", isError: second.ok == false)
        if second.ok {
            log.add("verify", PhotoLibraryBridge.verify(identifier: second.identifier))
        }
        try? FileManager.default.removeItem(at: retryURL)
        return SaveOutcome(ok: second.ok, identifier: second.identifier, errorDomain: second.errorDomain, errorCode: second.errorCode,
                           message: second.ok ? "saved after re-encode" : second.message, savedPath: file.url.path, attempts: attempts)
    }
}
