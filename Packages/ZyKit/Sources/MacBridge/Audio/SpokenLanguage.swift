import Foundation
import NaturalLanguage

/// A voice the system can read with.
public struct SpeechVoice: Hashable, Sendable {
    public let identifier: String
    public let name: String
    /// BCP 47, for example `en-US` or `zh-CN`.
    public let language: String
    /// 1 default, 2 enhanced, 3 premium.
    public let quality: Int
    /// Joke voices (Bells, Bubbles, Zarvox, ...): never picked by language.
    public let isNovelty: Bool
    /// The user's Personal Voice: never picked by language.
    public let isPersonal: Bool

    public init(
        identifier: String, name: String, language: String, quality: Int = 1, isNovelty: Bool = false,
        isPersonal: Bool = false
    ) {
        self.identifier = identifier
        self.name = name
        self.language = language
        self.quality = quality
        self.isNovelty = isNovelty
        self.isPersonal = isPersonal
    }
}

/// The language a piece of text is written in, for choosing a voice.
///
/// Chinese, Japanese and Korean are told apart by their characters first:
/// a short Chinese sentence with an English app name in it ("打开 Chrome")
/// is Chinese, which a statistical guess alone often gets wrong. Other text
/// goes to `NLLanguageRecognizer`; a guess it is not confident about gives
/// nil, and the caller falls back to the user's language.
public enum SpokenLanguage {
    /// Below this the recognizer's best guess is not used.
    static let minimumConfidence = 0.5

    /// A BCP 47 language (`en`, `fr`, `zh-Hans`, `zh-Hant`, `ja`, `ko`), or
    /// nil when the text gives no clear answer.
    public static func detect(_ text: String) -> String? {
        var han = 0, kana = 0, hangul = 0
        for s in text.unicodeScalars {
            switch s.value {
            case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9D: kana += 1
            case 0xAC00...0xD7AF, 0x1100...0x11FF, 0x3130...0x318F: hangul += 1
            case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0xF900...0xFAFF, 0x20000...0x2EBEF: han += 1
            default: break
            }
        }
        // One CJK character is about a syllable; a Latin word is one or two.
        let words = latinWords(in: text)
        if kana > 0, kana + han >= words { return "ja" }
        if hangul > 0, hangul + han >= words { return "ko" }
        if han > 0, han >= words { return chineseScript(of: text) }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let best = recognizer.languageHypotheses(withMaximum: 1).first, best.value >= minimumConfidence else {
            return nil
        }
        return best.key.rawValue
    }

    /// `zh-Hans` or `zh-Hant`; simplified when the text does not tell.
    static func chineseScript(of text: String) -> String {
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = [.simplifiedChinese, .traditionalChinese]
        recognizer.processString(text)
        return recognizer.dominantLanguage == .traditionalChinese ? "zh-Hant" : "zh-Hans"
    }

    static func latinWords(in text: String) -> Int {
        var count = 0
        var inWord = false
        for s in text.unicodeScalars {
            let latin = (0x41...0x5A).contains(s.value) || (0x61...0x7A).contains(s.value) || (0xC0...0x24F).contains(s.value)
            if latin, !inWord { count += 1 }
            inWord = latin
        }
        return count
    }

    /// The language `AVSpeechSynthesisVoice(language:)` understands:
    /// `zh-Hans` reads as `zh-CN`, `zh-Hant` as `zh-TW`; others unchanged.
    public static func speechLocale(for language: String) -> String {
        let tag = Tag(language)
        guard tag.base == "zh" else { return language }
        if let region = tag.region { return "zh-" + region }
        return tag.script == "Hant" ? "zh-TW" : "zh-CN"
    }

    /// The parts of a BCP 47 tag that matter for voices.
    struct Tag: Equatable {
        let base: String
        let script: String?
        let region: String?

        init(_ identifier: String) {
            let parts = identifier.replacingOccurrences(of: "_", with: "-").split(separator: "-").map(String.init)
            base = parts.first?.lowercased() ?? ""
            var script: String?
            var region: String?
            for part in parts.dropFirst() {
                if part.count == 4, part.allSatisfy(\.isLetter), script == nil {
                    script = part.prefix(1).uppercased() + part.dropFirst().lowercased()
                } else if (part.count == 2 && part.allSatisfy(\.isLetter)) || (part.count == 3 && part.allSatisfy(\.isNumber)),
                    region == nil
                {
                    region = part.uppercased()
                }
            }
            self.script = script
            self.region = region
        }

        /// The Chinese script a voice reads, from its region when no script is named.
        var chineseScript: String {
            if let script { return script }
            switch region {
            case "TW", "HK", "MO": return "Hant"
            default: return "Hans"
            }
        }
    }
}

/// Chooses the voice for a language.
///
/// 1. The voice the user chose in Settings, when it speaks the language.
/// 2. Otherwise the best voice of that language: for Chinese the right
///    script first (simplified: mainland and Singapore voices; traditional:
///    Taiwan, Hong Kong, Macao); for other languages the user's own region
///    first. Then higher quality (premium, enhanced), then the system's
///    default voice for the language.
///
/// Joke voices and Personal Voice are never chosen this way. Nil when no
/// installed voice speaks the language; the system then uses its default.
public enum VoicePicker {
    public static func pick(
        language: String, voices: [SpeechVoice], preferred: String?, systemDefault: String?, region: String?
    ) -> String? {
        let want = SpokenLanguage.Tag(language)
        guard !want.base.isEmpty else { return nil }
        let speaking = voices.filter { SpokenLanguage.Tag($0.language).base == want.base }
        if let preferred, speaking.contains(where: { $0.identifier == preferred }) { return preferred }
        let candidates = speaking.filter { !$0.isNovelty && !$0.isPersonal }
        func placeRank(_ v: SpeechVoice) -> Int {
            let tag = SpokenLanguage.Tag(v.language)
            if want.base == "zh" {
                let script = want.script ?? want.region.map { SpokenLanguage.Tag("zh-" + $0).chineseScript } ?? "Hans"
                return tag.chineseScript == script ? 0 : 1
            }
            let region = want.region ?? region
            guard let region else { return 0 }
            return tag.region == region ? 0 : 1
        }
        let best = candidates.min { a, b in
            let ka = (placeRank(a), -a.quality, a.identifier == systemDefault ? 0 : 1, a.identifier)
            let kb = (placeRank(b), -b.quality, b.identifier == systemDefault ? 0 : 1, b.identifier)
            return ka < kb
        }
        return best?.identifier
    }
}
