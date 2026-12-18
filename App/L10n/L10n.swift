import AppCore
import Foundation
import Observation

/// One `.xcstrings` table per screen, so parallel work on different screens
/// never edits the same file. A key's first component names its table:
/// `island.confirm.send.title` lives in `Island.xcstrings`.
enum StringTable: String, CaseIterable, Sendable {
    case island, settings, onboarding, history, voice, errors, common

    /// The compiled `.strings` file name.
    var fileName: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    init?(key: String) {
        guard let prefix = key.split(separator: ".", maxSplits: 1).first,
            let table = StringTable(rawValue: String(prefix))
        else { return nil }
        self = table
    }
}

/// Interface strings in the language the user picked.
///
/// English by default, never chosen from the system language. Switching takes
/// effect at once: views that read `l10n(...)` or `language` are refreshed by
/// Observation. Do not use `Text("key")`'s own lookup, which follows the
/// system language; pass `l10n("key")` instead, and apply
/// `.interfaceLanguage(l10n)` (App/Theme) so dates and numbers follow too.
///
/// The choice itself, first-launch handling and the app's own
/// `AppleLanguages` live in `LanguagePreference` (AppCore), where they are tested.
@MainActor @Observable
final class L10n {
    static let shared = L10n()

    @ObservationIgnored let preference: LanguagePreference

    init(defaults: UserDefaults = .standard, bundle: Bundle = .main) {
        preference = LanguagePreference(defaults: defaults, bundle: bundle)
    }

    var language: AppLanguage { preference.language }

    var locale: Locale { preference.locale }

    func setLanguage(_ newValue: AppLanguage) {
        preference.setLanguage(newValue)
    }

    /// The text for `key`, with placeholders filled from `arguments`.
    func callAsFunction(_ key: String, _ arguments: any CVarArg...) -> String {
        guard let table = StringTable(key: key) else {
            assertionFailure("string key without a known table prefix: \(key)")
            return key
        }
        return preference.text(key, table: table.fileName, arguments: arguments)
    }
}
