import Foundation

/// One result from the recognizer. A volatile result is a guess for the
/// audio after the last final one and is replaced by the next result; a final
/// result is settled and never changes.
public struct TranscriptUpdate: Sendable, Equatable {
    public let text: String
    public let isFinal: Bool
    /// The text is the whole transcript, replacing everything before it
    /// (cloud recognition settling what the on-device guess showed).
    public let replacesAll: Bool

    public init(text: String, isFinal: Bool, replacesAll: Bool = false) {
        self.text = text
        self.isFinal = isFinal
        self.replacesAll = replacesAll
    }
}

/// Puts recognizer results together into the text heard so far.
public struct TranscriptAccumulator: Sendable, Equatable {
    public private(set) var settled = ""
    public private(set) var volatile = ""

    public init() {}

    public mutating func apply(_ update: TranscriptUpdate) {
        if update.replacesAll {
            settled = update.isFinal ? update.text : ""
            volatile = update.isFinal ? "" : update.text
        } else if update.isFinal {
            settled = Self.join(settled, update.text)
            volatile = ""
        } else {
            volatile = update.text
        }
    }

    /// Settled text followed by the current guess, trimmed.
    public var text: String {
        Self.join(settled, volatile).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Joins two pieces of a transcript. Latin words get a space between
    /// them; Chinese and Japanese text, and pieces that already carry their
    /// own spacing, are joined as they are.
    static func join(_ a: String, _ b: String) -> String {
        guard let last = a.last, let first = b.first else { return a + b }
        if last.isWhitespace || first.isWhitespace { return a + b }
        if isCJK(last) || isCJK(first) { return a + b }
        if first.isPunctuation { return a + b }
        return a + " " + b
    }

    private static func isCJK(_ c: Character) -> Bool {
        c.unicodeScalars.contains { s in
            switch s.value {
            case 0x3000...0x303F, 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF,
                0xFF00...0xFFEF, 0x20000...0x2FA1F:
                return true
            default:
                return false
            }
        }
    }
}

/// Words that help the recognizer with names it would otherwise mishear
/// (app names, the user's own terms). Passed to the analyzer as contextual
/// strings.
public enum ContextualStrings {
    /// More than this many words help less than they cost; the caller puts
    /// the most useful ones first.
    public static let limit = 100

    /// Trimmed, without blanks and duplicates (ignoring case), first `limit`
    /// in the given order.
    public static func prepare(_ words: [String], limit: Int = ContextualStrings.limit) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for word in words {
            let w = word.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !w.isEmpty, w.count <= 64, seen.insert(w.lowercased()).inserted else { continue }
            out.append(w)
            if out.count == limit { break }
        }
        return out
    }
}

/// The language speech is recognized in. It follows the "speaking language"
/// setting; with none ("Follow system") it follows the system's languages,
/// unless the user switched the interface away from English.
public enum SpeechLanguage {
    /// The locale to listen in: the setting when there is one; otherwise,
    /// when the interface language is not English (English is everyone's
    /// default, so it says nothing about how the user speaks), that language,
    /// in the system's regional form when the system lists one; otherwise the
    /// first of the system's preferred languages; otherwise US English.
    ///
    /// `interface`: the interface language (BCP 47, `en` or `zh-Hans`).
    public static func locale(
        setting: String?, interface: String? = nil, preferredLanguages: [String] = systemLanguages()
    ) -> Locale {
        if let s = setting?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
            return Locale(identifier: s)
        }
        if let chosen = interface?.trimmingCharacters(in: .whitespacesAndNewlines), !chosen.isEmpty {
            let wanted = SpokenLanguage.Tag(chosen)
            if wanted.base != "en" {
                let match = preferredLanguages.first { language in
                    let tag = SpokenLanguage.Tag(language)
                    return tag.base == wanted.base && (wanted.script == nil || tag.script == wanted.script)
                }
                return Locale(identifier: match ?? chosen)
            }
        }
        if let first = preferredLanguages.first, !first.isEmpty {
            return Locale(identifier: first)
        }
        return Locale(identifier: "en-US")
    }

    /// The locale speech recognition listens in: `locale(setting:interface:)`
    /// mapped to a locale the recognizer has (`zh-Hans` becomes `zh-CN`).
    public static func recognitionLocale(
        setting: String?, interface: String? = nil, preferredLanguages: [String] = systemLanguages()
    ) -> Locale {
        let language = locale(setting: setting, interface: interface, preferredLanguages: preferredLanguages).identifier
        return Locale(identifier: SpokenLanguage.speechLocale(for: language))
    }

    /// The user's languages from System Settings. Not
    /// `Locale.preferredLanguages`: the app sets its own language list to
    /// the interface language, which must not change what it listens for.
    public static func systemLanguages() -> [String] {
        systemLanguages(
            global: { CFPreferencesCopyAppValue("AppleLanguages" as CFString, kCFPreferencesAnyApplication) },
            appLanguages: { Locale.preferredLanguages })
    }

    /// `systemLanguages()` with its two sources passed in: `global` reads
    /// `AppleLanguages` of the global domain (System Settings), and
    /// `appLanguages` is the app's own list, used only when the global one
    /// is missing.
    static func systemLanguages(global: () -> Any?, appLanguages: () -> [String]) -> [String] {
        if let languages = global() as? [String], !languages.isEmpty { return languages }
        return appLanguages()
    }
}
