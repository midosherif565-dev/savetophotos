import Foundation
import UserNotifications

public struct EngineOutcome {
    public let ok: Bool
    public let headline: String
    public let detail: String
    public let savedCount: Int
    public let usedPython: Bool

    public init(ok: Bool, headline: String, detail: String, savedCount: Int, usedPython: Bool) {
        self.ok = ok
        self.headline = headline
        self.detail = detail
        self.savedCount = savedCount
        self.usedPython = usedPython
    }
}

public enum SaveEngine {
    /// One run at a time across every entry point (button, intent, share
    /// handoff). Two runs would purge the same Work directory underneath each
    /// other and mix their logs.
    public static func handle(link: URL, progress: @escaping (String) -> Void) async -> EngineOutcome {
        guard await SaveGate.shared.begin() else {
            return EngineOutcome(ok: false,
                                 headline: "فيه عملية شغالة بالفعل. استنى تخلص الأول.",
                                 detail: "another run is in progress",
                                 savedCount: 0,
                                 usedPython: false)
        }
        let outcome = await run(link: link, progress: progress)
        await SaveGate.shared.end()
        return outcome
    }

    private static func run(link: URL, progress: @escaping (String) -> Void) async -> EngineOutcome {
        let log = RunLog.shared
        let context = EnvironmentProbe.summary()
        log.begin(link: link.absoluteString, context: context)

        if let unsupported = LinkIntake.isUnsupported(link) {
            let message = "\(unsupported) مفيهاش طريقة شغالة في النسخة دي. اللينك ده مش هينزل منه حاجة."
            log.add("link", "unsupported host \(LinkIntake.host(link))", isError: true)
            return finish(log: log, ok: false, headline: message, savedCount: 0, usedPython: false)
        }

        guard let work = DocumentsDirectory.workDirectory() else {
            log.add("storage", "no writable work directory", isError: true)
            return finish(log: log, ok: false, headline: "مفيش مكان للتحميل على الجهاز.", savedCount: 0, usedPython: false)
        }
        DocumentsDirectory.purgeWorkDirectory()
        let host = LinkIntake.host(link)
        log.add("link", link.absoluteString)
        log.add("host", host)
        let wantsVideo = videoHosts.contains { host.contains($0) }

        progress("بجهّز محرك التنزيل…")
        let pythonResult = await YtDlp.download(link: link, work: work, log: log, progress: progress)
        var files: [URL] = []
        var notes: [String] = []
        let usedPython = pythonResult.isEmpty == false
        if pythonResult.isEmpty, pythonResult.error.isEmpty == false {
            notes.append("محرك yt-dlp فشل: \(pythonResult.error.prefix(120))")
        }

        if pythonResult.isEmpty == false {
            let videoPart = pythonResult.parts.first(where: { $0.needsAudio })
            let audioPart = pythonResult.parts.first(where: { $0.kind == .audio })
            if let videoPart = videoPart, let audioPart = audioPart {
                let base = videoPart.url.deletingPathExtension().lastPathComponent
                let merged = work.appendingPathComponent("\(base).mp4")
                progress("بدمج الصوت مع الفيديو…")
                if let output = await Muxer.merge(video: videoPart.url, audio: audioPart.url, to: merged, log: log) {
                    files.append(output)
                } else {
                    notes.append("الدمج فشل، الفيديو هيتحفظ من غير صوت")
                    log.add("mux", "merge failed, saving the silent video", isError: true)
                    files.append(videoPart.url)
                }
            } else {
                for part in pythonResult.parts where part.kind == .image || part.kind == .video {
                    files.append(part.url)
                }
            }
        }

        if files.isEmpty {
            progress("بجرّب المسار الاحتياطي…")
            let candidates = await SwiftExtractor.candidates(for: link, log: log)
            for (index, candidate) in candidates.prefix(12).enumerated() {
                if wantsVideo, candidate.kind == .image, isThumbnail(candidate.url) {
                    log.add("download", "skipped thumbnail \(candidate.url.host ?? "?")")
                    continue
                }
                let extensionName = MediaInspector.fileExtension(for: sniffFromExtension(candidate.url), kind: candidate.kind)
                let suggested = candidate.url.deletingPathExtension().lastPathComponent
                    .replacingOccurrences(of: "/", with: "-")
                    .replacingOccurrences(of: ":", with: "-")
                let base = suggested.isEmpty ? "download-\(index + 1)" : String(suggested.prefix(60))
                let destination = work.appendingPathComponent("\(base).\(extensionName)")
                do {
                    progress("بنزّل من \(candidate.source)…")
                    let fetched = try await Downloader.file(candidate.url, destination: destination)
                    log.add("download", "\(candidate.kind.rawValue) \(fetched.byteCount) bytes, \(fetched.contentType ?? "no type"), from \(candidate.source)")
                    if candidate.source.contains("silent") { notes.append("اتحفظ من غير صوت") }
                    files.append(fetched.fileURL)
                } catch {
                    log.add("download", "failed \(candidate.url.host ?? "?") \(error)", isError: true)
                }
            }
            if files.isEmpty == false { notes.append("اتنزّل من المسار الاحتياطي مش من yt-dlp") }
        }

        if files.isEmpty {
            let reason = describeFailure(link: link, note: pythonResult.error, log: log)
            return finish(log: log, ok: false, headline: reason, savedCount: 0, usedPython: usedPython)
        }

        if files.count > 30 { notes.append("اتحفظ أول 30 من \(files.count)") }
        var saved = 0
        var savedVideo = false
        var failures: [String] = []
        for file in files.prefix(30) {
            let inspected = MediaInspector.inspect(url: file, contentType: nil)
            log.add("file", "\(file.lastPathComponent) \(inspected.byteSize) bytes sniffed \(inspected.sniff) -> \(inspected.kind.rawValue)")
            guard inspected.isUsable else {
                failures.append("\(file.lastPathComponent): \(inspected.sniff)")
                log.add("file", "not usable: \(inspected.sniff)", isError: true)
                try? FileManager.default.removeItem(at: file)
                continue
            }
            progress("بحفظ في الصور…")
            let outcome = await SavePath.save(file: inspected, log: log)
            if outcome.ok {
                saved += 1
                if inspected.kind == .video { savedVideo = true }
            } else {
                failures.append(outcome.shortError)
            }
            try? FileManager.default.removeItem(at: file)
        }
        DocumentsDirectory.purgeWorkDirectory()

        if wantsVideo, saved > 0, savedVideo == false {
            let message = saved == 1 ? "اتحفظت صورة واحدة (البوست ده صور مش فيديو)." : "اتحفظت \(saved) صور (البوست ده صور مش فيديو)."
            log.add("result", message)
            Notifier.post(title: "SaveToPhotos", body: message)
            return finish(log: log, ok: true, headline: message, savedCount: saved, usedPython: usedPython)
        }

        let ok = saved > 0
        var headline: String
        if ok {
            headline = saved == 1 ? "اتحفظ في الصور." : "اتحفظ \(saved) ملف في الصور."
            if failures.isEmpty == false { headline += " وفيه \(failures.count) فشلوا." }
            if notes.isEmpty == false { headline += " " + notes.joined(separator: " · ") }
        } else {
            headline = describeSaveFailure(failures: failures, log: log)
        }
        log.add("engine", usedPython ? "yt-dlp" : "swift fallback")
        Notifier.post(title: ok ? "SaveToPhotos" : "SaveToPhotos فشل", body: headline)
        return finish(log: log, ok: ok, headline: headline, savedCount: saved, usedPython: usedPython)
    }

    private static let videoHosts = ["youtube", "youtu.be", "instagram", "tiktok", "facebook", "twitter", "x.com", "vimeo", "snapchat"]

    private static func isThumbnail(_ url: URL) -> Bool {
        let host = (url.host ?? "").lowercased()
        let thumbHosts = ["ytimg", "ggpht", "yt3.googleusercontent", "cdninstagram", "fbcdn.net/v", "tiktokcdn.com/img", "scontent"]
        return thumbHosts.contains { host.contains($0) }
    }

    private static func finish(log: RunLog, ok: Bool, headline: String, savedCount: Int, usedPython: Bool) -> EngineOutcome {
        let record = log.record(ok: ok, summary: headline)
        RunStore.save(record)
        return EngineOutcome(ok: ok, headline: headline, detail: RunStore.format(record), savedCount: savedCount, usedPython: usedPython)
    }

    private static func sniffFromExtension(_ url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "mp4", "m4v": return "mp4 (isom)"
        case "mov": return "mov"
        case "webm", "mkv": return "webm/mkv"
        case "jpg", "jpeg": return "jpeg"
        case "png": return "png"
        case "gif": return "gif"
        case "webp": return "webp"
        default: return ""
        }
    }

    private static func describeFailure(link: URL, note: String, log: RunLog) -> String {
        let host = LinkIntake.host(link)
        let python = PythonRuntime.shared.status
        if python.isReady == false {
            return "محرك بايثون مش شغال (\(python.arabic))، والمسار الاحتياطي ملقاش حاجة. شوف شاشة التشخيص."
        }
        if host.contains("instagram") || host.contains("facebook") {
            return "انستجرام وفيسبوك محتاجين محاكاة متصفح (curl_cffi) وده لسه مش في النسخة دي."
        }
        if note.contains("login") || note.contains("Sign in") || note.contains("cookies") || note.contains("bot") {
            return "الموقع طالب تسجيل دخول أو حاجب الطلب. التطبيق مش بيحتفظ بكوكيز ولا بيسجّل دخول، فمفيش طريقة يكمّل."
        }
        if python.isReady == false {
            return "محرك بايثون مش شغال (\(python.arabic))، والمسار الاحتياطي ملقاش حاجة. شوف شاشة التشخيص."
        }
        if note.isEmpty == false {
            return "مفيش حاجة اتنزلت. آخر سبب من yt-dlp: \(note.prefix(160))"
        }
        return "مفيش حاجة اتنزلت من اللينك ده."
    }

    private static func describeSaveFailure(failures: [String], log: RunLog) -> String {
        let combined = failures.joined(separator: " | ")
        if combined.contains("3302") { return "الصور رفضت الملف (3302) حتى بعد إعادة الترميز." }
        if combined.contains("Permission") { return "التطبيق مش مسموح له يضيف صور. افتح الإعدادات واسمح له." }
        if combined.contains("webm") { return "الملف webm/VP9 ومش بيتحول على الجهاز." }
        if combined.contains("gif") { return "GIF الصور رفضته، والنسخة دي مش بتقدر تحوّله من غير ما تفقد الحركة." }
        if failures.isEmpty { return "الملف اتنزل بس ماحصلش حفظ." }
        return "الملف اتنزل بس الصور رفضته: \(failures[0])"
    }
}

public enum Notifier {
    public static func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// Without a delegate iOS suppresses the banner while the app is open, so the
    /// "saved" notification he relies on never appeared.
    public static func installDelegate() {
        UNUserNotificationCenter.current().delegate = ForegroundPresenter.shared
    }

    public static func post(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }
}

final class ForegroundPresenter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ForegroundPresenter()

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}
