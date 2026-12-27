import Foundation
import SwiftUI
import UIKit
import SaveCore

@MainActor
final class AppModel: ObservableObject {
    @Published var linkText: String = ""
    @Published var busy: Bool = false
    @Published var headline: String = ""
    @Published var progress: String = ""
    @Published var report: String = ""
    @Published var permission: PhotoAccess = .notDetermined
    @Published var autoSaveFromClipboard: Bool = true
    @Published var lastSummary: String = ""
    @Published var clipboardNote: String = ""
    @Published var clipboardHasText: Bool = false
    @Published var pythonChecked: Bool = false
    @Published var hasExtension: Bool = true
    @Published var engineReport: String = ""

    private var lastClipboardHandled: String?

    init() {
        hasExtension = BundleInspector.embeddedExtensions().isEmpty == false
        permission = PhotoLibraryBridge.addOnlyStatus()
        if let record = RunStore.load() {
            lastSummary = "آخر محاولة: \(record.ok ? "نجحت" : "فشلت") — \(record.summary)"
            report = RunStore.format(record)
        }
    }

    func onLaunch() {
        Notifier.installDelegate()
        Notifier.requestPermission()
        refreshPermission()
        clipboardHasText = UIPasteboard.general.hasStrings
    }

    func refreshPermission() {
        permission = PhotoLibraryBridge.addOnlyStatus()
    }

    func requestPermission() async {
        permission = await PhotoLibraryBridge.requestAddOnly()
    }

    /// Called on every foreground. `hasStrings` does not read the contents, so it
    /// raises no "Allow Paste" alert; the actual read only happens when he taps.
    func noteClipboardPresence() {
        clipboardHasText = UIPasteboard.general.hasStrings
    }

    /// The only place that reads the pasteboard, and only from a tap, because
    /// reading it makes iOS ask "Allow Paste" and a refusal would silently lose
    /// the link.
    func pasteFromClipboard() {
        guard let text = Pasteboard.string(), text.isEmpty == false else {
            clipboardNote = "الحافظة فاضية أو القراءة اتلغت. الصق اللينك في الخانة بإيدك."
            clipboardHasText = false
            return
        }
        guard let url = LinkIntake.firstURL(in: text) else {
            clipboardNote = "مفيش لينك في اللي في الحافظة."
            return
        }
        lastClipboardHandled = text
        linkText = url.absoluteString
        let handoff = text.hasPrefix(LinkIntake.pasteboardMarker)
        clipboardNote = handoff ? "وصل من الإضافة: \(url.host ?? "")" : "ده لينك من الحافظة (مش من الإضافة)"
        clipboardHasText = false
        if handoff {
            Pasteboard.clear()
            if autoSaveFromClipboard { start(url) }
        }
    }

    func saveTyped() {
        guard let url = LinkIntake.firstURL(in: linkText) else {
            headline = "مفيش لينك صالح في الخانة."
            return
        }
        start(url)
    }

    func start(_ url: URL) {
        guard busy == false else { return }
        busy = true
        headline = ""
        progress = "بنبدأ…"
        report = ""
        let link = url
        Task.detached(priority: .userInitiated) { [weak self] in
            let outcome = await Timeout.run(seconds: 900, fallback: EngineOutcome(ok: false, headline: "العملية خدت وقت أطول من اللازم واتلغت.", detail: "timeout", savedCount: 0, usedPython: false)) {
                await SaveEngine.handle(link: link, progress: { line in
                    Task { @MainActor in self?.progress = line }
                })
            }
            await MainActor.run {
                guard let self = self else { return }
                self.busy = false
                self.headline = outcome.headline
                self.progress = ""
                self.report = outcome.detail
                self.lastSummary = "آخر محاولة: \(outcome.ok ? "نجحت" : "فشلت") — \(outcome.headline)"
                self.permission = PhotoLibraryBridge.addOnlyStatus()
                self.pythonChecked = true
            }
        }
    }

    func runEngineTest() {
        guard busy == false else { return }
        busy = true
        headline = ""
        progress = "بنجرب محرك بايثون و yt-dlp…"
        Task.detached(priority: .userInitiated) { [weak self] in
            let text = await Timeout.run(seconds: 120, fallback: "الفحص خد وقت أطول من اللازم. جرب تاني.") {
                await PythonRuntime.shared.probe()
            }
            await MainActor.run {
                guard let self = self else { return }
                self.busy = false
                self.progress = ""
                self.engineReport = text
                self.pythonChecked = true
                self.headline = text.contains("FAILED") || text.contains("not ready")
                    ? "المحرك فيه مشكلة — التفاصيل تحت."
                    : "المحرك شغال: بايثون و yt-dlp اتقرأوا."
            }
        }
    }

    func runSelfTest() {
        guard busy == false else { return }
        busy = true
        headline = ""
        report = ""
        progress = "بنجرب الحفظ في الصور…"
        Task.detached(priority: .userInitiated) { [weak self] in
            guard await SaveGate.shared.begin() else {
                await MainActor.run {
                    self?.busy = false
                    self?.progress = ""
                    self?.headline = "فيه عملية شغالة بالفعل. استنى تخلص."
                }
                return
            }
            let log = RunLog.shared
            log.begin(link: "self-test", context: EnvironmentProbe.summary())
            log.add("self-test", "starting a one-pixel save to separate permission problems from download problems")
            let outcome = await SelfTest.run(log: log)
            await MainActor.run {
                guard let self = self else { return }
                self.busy = false
                self.headline = outcome
                self.progress = ""
                self.report = log.plainText(ok: outcome.contains("نجح"), summary: outcome)
                RunStore.save(log.record(ok: outcome.contains("نجح"), summary: outcome))
                self.permission = PhotoLibraryBridge.addOnlyStatus()
            }
            await SaveGate.shared.end()
        }
    }
}

enum SelfTest {
    static func run(log: RunLog) async -> String {
        let size = CGSize(width: 64, height: 64)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { context in
            UIColor.systemGreen.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let text = "SP" as NSString
            text.draw(at: CGPoint(x: 12, y: 20), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 26), .foregroundColor: UIColor.white])
        }
        guard let data = image.pngData() else { return "فشل اختبار الحفظ: مفيش صورة اتعملت." }
        guard let work = DocumentsDirectory.workDirectory() else { return "فشل اختبار الحفظ: مفيش مجلد كتابة." }
        let url = work.appendingPathComponent("self-test.png")
        do { try data.write(to: url, options: .atomic) } catch { return "فشل اختبار الحفظ: \(error.localizedDescription)" }
        let file = MediaInspector.inspect(url: url, contentType: "image/png")
        let outcome = await SavePath.save(file: file, log: log)
        try? FileManager.default.removeItem(at: url)
        if outcome.ok { return "اختبار الحفظ نجح: صور بتحفظ عادي." }
        return "اختبار الحفظ فشل: \(outcome.shortError)"
    }
}
