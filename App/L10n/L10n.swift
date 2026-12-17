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
/// system language; pass `l10n("key")` instead, and set
/// `.environment(\.locale, l10n.locale)` for dates and numbers.
@MainActor @Observable
final class L10n {
    static let shared = L10n()

    /// The user's choice, stored until the settings store takes over.
    static let defaultsKey = "interfaceLanguage"

    private(set) var language: AppLanguage

    @ObservationIgnored private var tables: LocalizedTables
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let bundle: Bundle

    init(defaults: UserDefaults = .standard, bundle: Bundle = .main) {
        self.defaults = defaults
        self.bundle = bundle
        let language = AppLanguage(storedValue: defaults.string(forKey: Self.defaultsKey))
        self.language = language
        self.tables = LocalizedTables(bundle: bundle, language: language)
        syncSystemLanguage()
    }

    var locale: Locale { language.locale }

    func setLanguage(_ newValue: AppLanguage) {
        guard newValue != language else { return }
        language = newValue
        tables = LocalizedTables(bundle: bundle, language: newValue)
        defaults.set(newValue.rawValue, forKey: Self.defaultsKey)
        syncSystemLanguage()
    }

    /// The text for `key`, with placeholders filled from `arguments`.
    func callAsFunction(_ key: String, _ arguments: any CVarArg...) -> String {
        _ = language  // register the dependency so a language switch refreshes the caller
        guard let table = StringTable(key: key) else {
            assertionFailure("string key without a known table prefix: \(key)")
            return key
        }
        return tables.format(key, table: table.fileName, arguments: arguments)
    }

    /// System permission prompts read `InfoPlist.strings` in the app's
    /// preferred language, so keep that preference equal to the user's choice.
    private func syncSystemLanguage() {
        defaults.set([language.rawValue], forKey: "AppleLanguages")
    }
}
