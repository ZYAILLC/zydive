import Foundation

/// The interface language the user picked, and the strings in it.
///
/// - English on first launch, whatever the system language is. Only an
///   explicit choice (onboarding or General settings) changes it.
/// - Switching is immediate: `language` is observable, and every lookup made
///   after `setLanguage(_:)` returns the new language. Views that read
///   `text(...)` or `language` are refreshed by Observation; nothing restarts.
/// - The choice is kept in `defaults` under `storageKey`.
/// - The app's own `AppleLanguages` is kept equal to the choice, so that the
///   texts macOS shows for the app (permission prompts from
///   `InfoPlist.strings`, standard menu items) follow it from the next launch
///   on. Whether a permission prompt shown during the very first launch on a
///   Chinese system is already in English is unverified: the system may have
///   read the preferred languages before this runs.
@MainActor @Observable
public final class LanguagePreference {
    /// Where the choice is stored.
    public static let storageKey = "interfaceLanguage"
    /// The per-app preferred languages that macOS reads for system-provided text.
    public static let systemLanguagesKey = "AppleLanguages"

    public private(set) var language: AppLanguage

    /// True when no choice was stored yet, that is, on the first launch.
    @ObservationIgnored public let isFirstLaunch: Bool

    @ObservationIgnored private var tables: LocalizedTables
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let bundle: Bundle

    public init(defaults: UserDefaults, bundle: Bundle) {
        self.defaults = defaults
        self.bundle = bundle
        let stored = defaults.string(forKey: Self.storageKey)
        isFirstLaunch = stored == nil
        let language = AppLanguage(storedValue: stored)
        self.language = language
        tables = LocalizedTables(bundle: bundle, language: language)
        if stored != language.rawValue {
            // First launch, or a value this version does not know: settle on
            // the language actually shown.
            defaults.set(language.rawValue, forKey: Self.storageKey)
        }
        syncSystemLanguages()
    }

    /// Locale for dates and numbers in the interface language.
    public var locale: Locale { language.locale }

    /// Switches the interface language at once and remembers the choice.
    public func setLanguage(_ newValue: AppLanguage) {
        guard newValue != language else { return }
        tables = LocalizedTables(bundle: bundle, language: newValue)
        language = newValue
        defaults.set(newValue.rawValue, forKey: Self.storageKey)
        syncSystemLanguages()
    }

    /// The text for `key` in `table` with its placeholders filled in.
    public func text(_ key: String, table: String, arguments: [any CVarArg] = []) -> String {
        _ = language  // register the dependency, so a switch refreshes the caller
        return tables.format(key, table: table, arguments: arguments)
    }

    /// Always written to the app's own domain, even when the merged value
    /// already matches: an unset key would follow a later change of the
    /// system language.
    private func syncSystemLanguages() {
        defaults.set([language.rawValue], forKey: Self.systemLanguagesKey)
    }
}
