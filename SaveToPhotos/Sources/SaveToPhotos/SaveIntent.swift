import Foundation
import AppIntents
import SaveCore

struct SaveLinkIntent: AppIntent {
    static var title: LocalizedStringResource = "احفظ لينك في الصور"
    static var description: IntentDescription = IntentDescription("ينزّل اللينك ويحفظه في مكتبة الصور.")
    static var openAppWhenRun: Bool = true

    @Parameter(title: "اللينك")
    var link: String

    init() {}

    init(link: String) {
        self.link = link
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let url = LinkIntake.firstURL(in: link) else {
            return .result(dialog: IntentDialog(stringLiteral: "مفيش لينك صالح."))
        }
        let outcome = await SaveEngine.handle(link: url, progress: { _ in })
        return .result(dialog: IntentDialog(stringLiteral: outcome.headline))
    }
}

struct SaveToPhotosShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SaveLinkIntent(),
                    phrases: ["احفظ لينك في \(.applicationName)", "Save a link with \(.applicationName)"],
                    shortTitle: "احفظ لينك",
                    systemImageName: "square.and.arrow.down")
    }
}
