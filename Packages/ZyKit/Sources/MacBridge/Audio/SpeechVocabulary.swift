import Foundation

/// What is known when the talk key goes down that tells the recognizer which
/// names to expect.
public struct VocabularyInputs: Sendable, Equatable {
    /// The user's own common words, in the order they keep them.
    public var commonWords: [String]
    /// The front window's title; nil when unknown or when the front app is
    /// on the never-look list.
    public var windowTitle: String?
    /// Running apps with a Dock icon, the front app first.
    public var runningApps: [String]
    /// Installed apps, the ones the speech model is least likely to know
    /// (not Apple's) first.
    public var installedApps: [String]

    public init(
        commonWords: [String] = [], windowTitle: String? = nil, runningApps: [String] = [], installedApps: [String] = []
    ) {
        self.commonWords = commonWords
        self.windowTitle = windowTitle
        self.runningApps = runningApps
        self.installedApps = installedApps
    }
}

/// The contextual strings for one recording: the user's common words first,
/// then terms from the front window's title, the running apps and the
/// installed apps, at most `ContextualStrings.limit` in all. The words stay
/// on this Mac: they go to the on-device recognizer only and are never
/// logged.
public enum SpeechVocabulary {
    /// At most this many terms come from the window title.
    public static let maxTitleTerms = 8
    /// The recognizer handles short phrases best (one or two words).
    public static let maxPhraseWords = 3
    /// Longer title pieces are split into words.
    public static let maxPhraseCharacters = 32

    public static func words(_ inputs: VocabularyInputs, limit: Int = ContextualStrings.limit) -> [String] {
        var out = inputs.commonWords
        if let title = inputs.windowTitle { out += titleTerms(title) }
        out += inputs.runningApps.flatMap(spokenForms)
        out += inputs.installedApps.flatMap(spokenForms)
        return ContextualStrings.prepare(out, limit: limit)
    }

    /// Makers' names people leave out when they say an app's name.
    static let makers = ["Google", "Microsoft", "Adobe", "Apple", "Mozilla", "JetBrains", "Tencent", "Alibaba"]

    /// How people say an app's name: the name itself and, for "Google
    /// Chrome" or "Microsoft Excel", the name without the maker. Names longer
    /// than `maxPhraseWords` words keep only that shorter form, if any.
    static func spokenForms(_ appName: String) -> [String] {
        let name = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return [] }
        var forms: [String] = []
        let words = name.split(whereSeparator: \.isWhitespace)
        if words.count <= maxPhraseWords { forms.append(name) }
        if words.count >= 2, makers.contains(where: { $0.caseInsensitiveCompare(words[0]) == .orderedSame }) {
            let rest = words.dropFirst()
            if rest.count <= maxPhraseWords { forms.append(rest.joined(separator: " ")) }
        }
        return forms
    }

    /// Separators between the parts of a window title ("Issues · owner/repo
    /// · GitHub — Google Chrome").
    private static let titleSeparators: [String] = [
        " - ", " — ", " – ", " · ", " | ", " • ", " : ", ": ", " / ", " > ", " » ", "|", "·", "•", "—", "–",
        "\u{3001}", "\u{FF0C}", "\u{3002}", "\u{FF1A}", ",", "(", ")", "[", "]", "\u{300C}", "\u{300D}",
        "\u{201C}", "\u{201D}", "\"",
    ]

    /// Short, name-like parts of a window title, at most `maxTitleTerms`.
    /// A short part is kept as it is; a longer one gives its name-like
    /// words (with a capital letter after the first letter or a digit, like
    /// "GitHub" or "iOS", or all capitals, like "PR"). Addresses, paths,
    /// e-mail addresses and plain numbers ("2026", "#42") are left out.
    static func titleTerms(_ title: String) -> [String] {
        var parts = [title.trimmingCharacters(in: .whitespacesAndNewlines)]
        for separator in titleSeparators {
            parts = parts.flatMap { $0.components(separatedBy: separator) }
        }
        var terms: [String] = []
        for raw in parts {
            let part = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard part.count >= 2, !looksLikeAddress(part) else { continue }
            let words = part.split(whereSeparator: \.isWhitespace).map(String.init)
            if words.count <= maxPhraseWords, part.count <= maxPhraseCharacters {
                if !isNumber(part) { terms.append(part) }
            } else {
                terms += words.filter { isNameLike($0) && !looksLikeAddress($0) }
            }
        }
        return Array(ContextualStrings.prepare(terms, limit: maxTitleTerms))
    }

    private static func looksLikeAddress(_ s: String) -> Bool {
        s.contains("@") || s.contains("://") || s.contains("/") || s.contains("\\") || s.hasPrefix("~")
            || s.hasPrefix("www.")
    }

    private static func isNumber(_ s: String) -> Bool {
        s.unicodeScalars.allSatisfy { CharacterSet.decimalDigits.contains($0) || "#.,:-% ".unicodeScalars.contains($0) }
    }

    /// "GitHub", "iOS", "PR", "macOS", "Xcode16": mixed case with a capital
    /// after the first letter, all capitals (2 to 6 letters), or letters
    /// and digits.
    static func isNameLike(_ word: String) -> Bool {
        let w = word.trimmingCharacters(in: .punctuationCharacters)
        let scalars = Array(w.unicodeScalars)
        guard scalars.count >= 2, scalars.count <= maxPhraseCharacters,
            scalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == ".") })
        else { return false }
        let letters = scalars.filter { CharacterSet.letters.contains($0) }
        guard !letters.isEmpty else { return false }
        let upper = CharacterSet.uppercaseLetters
        if letters.count == scalars.count, letters.count <= 6, letters.allSatisfy({ upper.contains($0) }) { return true }
        let lower = CharacterSet.lowercaseLetters
        if letters.contains(where: { lower.contains($0) }), scalars.dropFirst().contains(where: { upper.contains($0) }) {
            return true
        }
        return scalars.contains { CharacterSet.decimalDigits.contains($0) } && letters.count >= 2
    }
}
