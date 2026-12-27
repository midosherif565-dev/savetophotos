import Foundation

public struct ProvisioningProfile {
    public let name: String
    public let applicationIdentifier: String?
    public let teamIdentifier: String?
    public let appGroups: [String]
    public let keychainGroups: [String]
    public let getTaskAllow: Bool?
    public let expiration: Date?
    public let bytes: Int

    public var expirationText: String {
        guard let expiration = expiration else { return "غير معروف" }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let days = Calendar.current.dateComponents([.day], from: Date(), to: expiration).day ?? 0
        let suffix = days < 0 ? "منتهي" : "باقي \(days) يوم"
        return "\(formatter.string(from: expiration)) (\(suffix))"
    }
}

public struct ExtensionInfo {
    public let name: String
    public let bundleIdentifier: String
    public let version: String
    public let path: String
    public let profile: ProvisioningProfile?
}

public enum BundleInspector {
    /// Reads the CMS-wrapped provisioning profile that the signer embedded. This
    /// is the only honest way to see what the signature actually granted: the App
    /// Group, the application-identifier (a signer that renames the bundle id
    /// shows up here), and the expiry of a free 7-day profile.
    public static func profile(inBundleAt url: URL) -> ProvisioningProfile? {
        let path = url.appendingPathComponent("embedded.mobileprovision").path
        guard let data = FileManager.default.contents(atPath: path), data.count > 0 else { return nil }
        guard let text = String(data: data, encoding: .isoLatin1) else { return nil }
        guard let start = text.range(of: "<?xml"), let end = text.range(of: "</plist>") else { return nil }
        let plistText = String(text[start.lowerBound..<end.upperBound])
        guard let plistData = plistText.data(using: .utf8),
              let object = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil),
              let dictionary = object as? [String: Any] else { return nil }

        let entitlements = (dictionary["Entitlements"] as? [String: Any]) ?? [:]
        let name = (dictionary["Name"] as? String) ?? "?"
        let applicationIdentifier = entitlements["application-identifier"] as? String
        var team = entitlements["com.apple.developer.team-identifier"] as? String
        if team == nil { team = (dictionary["TeamIdentifier"] as? [String])?.first }
        let appGroups = (entitlements["com.apple.security.application-groups"] as? [String]) ?? []
        let keychainGroups = (entitlements["keychain-access-groups"] as? [String]) ?? []
        let getTaskAllow = entitlements["get-task-allow"] as? Bool
        let expiration = dictionary["ExpirationDate"] as? Date

        return ProvisioningProfile(name: name,
                                   applicationIdentifier: applicationIdentifier,
                                   teamIdentifier: team,
                                   appGroups: appGroups,
                                   keychainGroups: keychainGroups,
                                   getTaskAllow: getTaskAllow,
                                   expiration: expiration,
                                   bytes: data.count)
    }

    public static func appProfile() -> ProvisioningProfile? {
        profile(inBundleAt: Bundle.main.bundleURL)
    }

    public static func embeddedExtensions() -> [ExtensionInfo] {
        var found: [ExtensionInfo] = []
        guard let plugins = Bundle.main.builtInPlugInsURL else { return found }
        let items = (try? FileManager.default.contentsOfDirectory(at: plugins, includingPropertiesForKeys: nil)) ?? []
        for item in items where item.pathExtension.lowercased() == "appex" {
            guard let bundle = Bundle(url: item) else { continue }
            let identifier = bundle.bundleIdentifier ?? "?"
            let version = (bundle.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "?"
            found.append(ExtensionInfo(name: item.lastPathComponent,
                                       bundleIdentifier: identifier,
                                       version: version,
                                       path: item.path,
                                       profile: profile(inBundleAt: item)))
        }
        return found
    }
}
