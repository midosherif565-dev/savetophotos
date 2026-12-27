import UIKit
import UniformTypeIdentifiers
import SaveCore

/// The extension never downloads. It lifts the URL out of the share, puts it on
/// the clipboard, and asks the app to open. If the scheme open is blocked the
/// clipboard still carries the link, and the app picks it up on launch. Nothing
/// here needs an App Group, a shared container, or a working Python runtime.
final class ShareViewController: UIViewController {

    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private let statusLabel = UILabel()
    private let doneButton = UIButton(type: .system)
    private var finished = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        buildUI()
        Task { await handleShare() }
    }

    private func buildUI() {
        titleLabel.text = "SaveToPhotos"
        titleLabel.font = .boldSystemFont(ofSize: 22)
        titleLabel.textAlignment = .right

        detailLabel.text = "بناخد اللينك ونكمّل في التطبيق."
        detailLabel.font = .systemFont(ofSize: 15)
        detailLabel.textColor = .secondaryLabel
        detailLabel.numberOfLines = 0
        detailLabel.textAlignment = .right

        statusLabel.text = "بجهّز…"
        statusLabel.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 0
        statusLabel.textAlignment = .right

        doneButton.setTitle("تم", for: .normal)
        doneButton.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        doneButton.addTarget(self, action: #selector(close), for: .touchUpInside)
        doneButton.isHidden = true

        let stack = UIStackView(arrangedSubviews: [titleLabel, detailLabel, statusLabel, doneButton])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24)
        ])
        view.semanticContentAttribute = .forceRightToLeft
    }

    private func providers() -> [NSItemProvider] {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else { return [] }
        return items.flatMap { $0.attachments ?? [] }
    }

    private func handleShare() async {
        var text: String?
        for provider in providers() {
            if let value = await loadText(from: provider) {
                text = value
                break
            }
        }

        guard let raw = text, let link = LinkIntake.firstURL(in: raw) else {
            let count = providers().count
            Pasteboard.copy(LinkIntake.pasteboardMarker + "no-link \(count) item(s) at \(stamp())")
            await MainActor.run {
                statusLabel.text = "مفيش لينك في اللي اتبعت. ابعت لينك أو نص فيه لينك."
                doneButton.isHidden = false
            }
            return
        }

        // The clipboard is the durable record: the app reads it on launch even
        // when there is no App Group and no shared container, and the link sits
        // inside the same line so the pickup still finds it.
        Pasteboard.copy(LinkIntake.pasteboardMarker + "captured \(link.absoluteString) at \(stamp())")
        await MainActor.run {
            statusLabel.text = "اللينك اتحفظ في الحافظة:\n\(link.absoluteString)"
        }

        if let url = URL(string: "savetophotos://save?url=\(encoded(link.absoluteString))") {
            extensionContext?.open(url, completionHandler: { [weak self] opened in
                Task { @MainActor in
                    guard let self = self else { return }
                    // A share extension cannot launch its host app: extensionContext.open
                    // is for Today widgets and returns false here. So the sheet stays and
                    // tells him exactly what to do, instead of closing on its own.
                    if opened {
                        self.statusLabel.text = "التطبيق فتح. لو ما فتحش، افتح SaveToPhotos بنفسك وهو هياخد اللينك."
                    } else {
                        self.statusLabel.text = "دلوقتي افتح تطبيق SaveToPhotos، وهو هياخد اللينك من الحافظة لوحده."
                    }
                    Pasteboard.copy(LinkIntake.pasteboardMarker + "captured \(link.absoluteString) opened=\(opened) at \(self.stamp())")
                    self.doneButton.isHidden = false
                }
            })
        } else {
            await MainActor.run {
                statusLabel.text = "اللينك اتنسخ. افتح تطبيق SaveToPhotos وهو هياخده من الحافظة."
                doneButton.isHidden = false
            }
        }
        await MainActor.run { self.doneButton.isHidden = false }
    }

    private func encoded(_ value: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=?+")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private func loadText(from provider: NSItemProvider) async -> String? {
        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            return await load(provider: provider, type: UTType.url.identifier) { item in
                if let url = item as? URL { return url.absoluteString }
                if let data = item as? Data { return String(data: data, encoding: .utf8) }
                return item as? String
            }
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            return await load(provider: provider, type: UTType.plainText.identifier) { item in
                if let string = item as? String { return string }
                if let data = item as? Data { return String(data: data, encoding: .utf8) }
                if let url = item as? URL { return url.absoluteString }
                return nil
            }
        }
        return nil
    }

    private func load(provider: NSItemProvider, type: String, transform: @escaping (NSSecureCoding?) -> String?) async -> String? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: type, options: nil) { item, _ in
                continuation.resume(returning: transform(item))
            }
        }
    }

    private func stamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: Date())
    }

    @objc private func close() {
        guard finished == false else { return }
        finished = true
        extensionContext?.completeRequest(returningItems: [], completionHandler: nil)
    }
}
