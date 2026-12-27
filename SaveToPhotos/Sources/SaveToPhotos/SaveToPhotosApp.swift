import SwiftUI
import SaveCore

@main
struct SaveToPhotosApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            HomeView(model: model)
                .environment(\.layoutDirection, .rightToLeft)
                .onOpenURL { url in
                    handle(url)
                }
                .onAppear { model.onLaunch() }
                .onChange(of: scenePhase) { phase in
                    if phase == .active {
                        model.refreshPermission()
                        model.noteClipboardPresence()
                    }
                }
        }
    }

    private func handle(_ url: URL) {
        guard url.scheme?.lowercased() == "savetophotos" else { return }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        if let raw = components?.queryItems?.first(where: { $0.name == "url" })?.value,
           let link = LinkIntake.firstURL(in: raw) ?? URL(string: raw) {
            model.linkText = link.absoluteString
            model.start(link)
        }
    }
}
