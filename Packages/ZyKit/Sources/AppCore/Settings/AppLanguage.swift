import Foundation

/// The interface language. English is the default and is never replaced by
/// the system language; the user switches explicitly.
public enum AppLanguage: String, Hashable, Sendable, Codable, CaseIterable {
    case english = "en"
    case simplifiedChinese = "zh-Hans"

    public static let `default`: AppLanguage = .english

    /// Reads a stored value. Anything unknown (including nil and the system
    /// language codes) falls back to English.
    public init(storedValue: String?) {
        self = storedValue.flatMap(AppLanguage.init(rawValue:)) ?? .default
    }

    /// Name of the `.lproj` folder that holds this language's strings.
    public var lprojName: String { rawValue }

    /// Locale for dates and numbers shown in this language.
    public var locale: Locale { Locale(identifier: rawValue) }
}

/// Looks up interface strings in one language's `.lproj` folder of a bundle,
/// regardless of the system's preferred languages.
///
/// A key missing in the chosen language falls back to English; a key missing
/// everywhere returns the key itself, which makes the gap visible (and
/// `scripts/check_strings.py` fails the build long before that).
public struct LocalizedTables: @unchecked Sendable {
    // @unchecked: `Bundle` is thread-safe for lookups but not marked Sendable
    // in every SDK; both stored bundles are never mutated.

    public let language: AppLanguage
    private let primary: Bundle?
    private let fallback: Bundle?

    public init(bundle: Bundle, language: AppLanguage) {
        self.language = language
        self.primary = Self.lproj(language, in: bundle)
        self.fallback = language == .english ? nil : Self.lproj(.english, in: bundle)
    }

    /// The text for `key` in `table` (the `.strings` file name without extension).
    public func string(_ key: String, table: String) -> String {
        // A sentinel that cannot be a real translation tells "missing" apart
        // from "translated to the same text as the key".
        let missing = "\u{0}missing\u{0}"
        for bundle in [primary, fallback].compactMap({ $0 }) {
            let value = bundle.localizedString(forKey: key, value: missing, table: table)
            if value != missing { return value }
        }
        return key
    }

    /// The text for `key` with its placeholders filled in. Plural variants
    /// (compiled to `.stringsdict`) are chosen by the numeric arguments.
    public func format(_ key: String, table: String, arguments: [any CVarArg]) -> String {
        let format = string(key, table: table)
        guard !arguments.isEmpty else { return format }
        return String(format: format, locale: language.locale, arguments: arguments)
    }

    private static func lproj(_ language: AppLanguage, in bundle: Bundle) -> Bundle? {
        bundle.path(forResource: language.lprojName, ofType: "lproj").flatMap(Bundle.init(path:))
    }
}
