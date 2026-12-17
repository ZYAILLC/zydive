import Foundation

/// The fixture's interface language. English unless the tester switches or
/// starts the app with `ZY_FIXTURE_LANG=zh-Hans`; never taken from the system.
enum FixtureLanguage: String, CaseIterable {
    case english = "en"
    case chinese = "zh-Hans"

    init(code: String?) {
        switch code?.lowercased() {
        case "zh-hans", "zh", "zh-cn": self = .chinese
        default: self = .english
        }
    }

    var locale: Locale { Locale(identifier: rawValue) }

    /// Short code for identifiers: `en`, `zh`.
    var code: String { self == .english ? "en" : "zh" }
}

/// Interface strings from `Fixture.xcstrings`, looked up in the chosen
/// language's `.lproj` folder regardless of the system language.
@MainActor
final class FixtureStrings {
    static let shared = FixtureStrings()
    nonisolated static let table = "Fixture"

    private(set) var language: FixtureLanguage = .english

    func setLanguage(_ language: FixtureLanguage) { self.language = language }

    /// The text for `key` in the current language.
    func callAsFunction(_ key: String) -> String { Self.lookup(key, in: language) }

    /// The text for `key` in `language`; English when missing, the key itself
    /// when missing everywhere (visible, and caught by the catalog test).
    nonisolated static func lookup(_ key: String, in language: FixtureLanguage) -> String {
        let missing = "\u{0}missing\u{0}"
        for code in [language.rawValue, FixtureLanguage.english.rawValue] {
            guard let path = Bundle.main.path(forResource: code, ofType: "lproj"), let bundle = Bundle(path: path)
            else { continue }
            let value = bundle.localizedString(forKey: key, value: missing, table: table)
            if value != missing { return value }
        }
        return key
    }
}

/// Shorthand for `FixtureStrings.shared(key)`.
@MainActor func tr(_ key: String) -> String { FixtureStrings.shared(key) }

/// Shorthand for `FixtureStrings.shared.format(key, ...)`.
@MainActor func trf(_ key: String, _ arguments: any CVarArg...) -> String {
    let format = FixtureStrings.lookup(key, in: FixtureStrings.shared.language)
    return String(format: format, locale: FixtureStrings.shared.language.locale, arguments: arguments)
}
