// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import Foundation

/// Exact names an installed app publishes, including those for languages
/// other than the user's ("备忘录" and "Notes" both name Notes). No substring
/// match and no fallback to the app in front.
public enum ApplicationNames {
    /// How a name matched a bundle. `identity`: its file name, bundle
    /// identifier, or a name in its own Info.plist. `localized`: only a
    /// translated name from one of its InfoPlist.strings.
    public enum Match: Equatable, Sendable { case identity, localized }

    public static func match(_ query: String, url: URL) -> Match? {
        func equal(_ candidate: String?) -> Bool {
            candidate?.caseInsensitiveCompare(query) == .orderedSame
        }
        if equal(url.lastPathComponent) || equal(url.deletingPathExtension().lastPathComponent) { return .identity }
        guard let bundle = Bundle(url: url) else { return nil }
        if equal(bundle.bundleIdentifier) { return .identity }
        let keys = ["CFBundleDisplayName", "CFBundleName"]
        if keys.contains(where: { equal(bundle.infoDictionary?[$0] as? String) }) { return .identity }
        for key in keys {
            for tag in bundle.localizations where tag != "Base" {
                let value = bundle.localizedString(
                    forKey: key, value: nil, table: "InfoPlist", localizations: [Locale.Language(identifier: tag)])
                if value != key, equal(value) { return .localized }
            }
        }
        return nil
    }

    /// The one installed app `name` names, for `open` when the plain file
    /// name and running-app lookups miss. A translated name never wins over
    /// another app's identity: when any bundle matches by file name, bundle
    /// identifier or Info.plist name, only those count. Two matches at the
    /// deciding level resolve to nothing.
    public static func installed(
        _ name: String,
        directories: [String] = OpenTarget.appDirectories(home: FileManager.default.homeDirectoryForCurrentUser.path)
    ) -> OpenTarget? {
        let query = name.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty, !query.contains("/"), !query.hasPrefix("~") else { return nil }
        var identity: [URL] = []
        var localized: [URL] = []
        for dir in directories {
            let urls =
                (try? FileManager.default.contentsOfDirectory(
                    at: URL(filePath: dir, directoryHint: .isDirectory), includingPropertiesForKeys: nil)) ?? []
            for url in urls where url.pathExtension.lowercased() == "app" {
                switch match(query, url: url) {
                case .identity?: identity.append(url)
                case .localized?: localized.append(url)
                case nil: break
                }
            }
        }
        let hits = identity.isEmpty ? localized : identity
        guard hits.count == 1, let url = hits.first else { return nil }
        return .app(path: url.path)
    }
}
