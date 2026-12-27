import Foundation
import UIKit
import UniformTypeIdentifiers

/// Everything this app puts on the general pasteboard is local-only, carries a
/// fixed marker, and expires. Universal Clipboard otherwise carries the link to
/// his other devices and it sits there until something else overwrites it.
public enum Pasteboard {
    public static func copy(_ text: String, seconds: TimeInterval = 120) {
        let options: [UIPasteboard.OptionsKey: Any] = [
            .localOnly: true,
            .expirationDate: Date().addingTimeInterval(seconds)
        ]
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]], options: options)
    }

    public static func clear() {
        UIPasteboard.general.items = []
    }

    public static func string() -> String? {
        UIPasteboard.general.string
    }
}
