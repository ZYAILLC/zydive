// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// What memory keeps of a request: one plain line of the user's own words,
/// or nothing at all when the request mentions a secret.
///
/// A request that names a password, key, code or token, or that contains a
/// string that looks like a key, a card number or a token, is dropped
/// whole: memory never keeps half a secret.
enum MemoryText {
    /// Longest entry kept, in Unicode scalars.
    static let maxChars = 200

    /// One line of `text`, capped, or nil when it is empty or mentions a secret.
    static func clean(_ text: String) -> String? {
        let line = PlainText.line(text)
        guard !line.isEmpty, !mentionsSecret(line) else { return nil }
        let scalars = Array(line.unicodeScalars.prefix(maxChars))
        var out = String.UnicodeScalarView()
        out.append(contentsOf: scalars)
        let kept = String(out).trimmingCharacters(in: .whitespaces)
        return kept.isEmpty ? nil : kept
    }

    // MARK: secrets

    /// Words that say the text is about a secret, matched as whole words,
    /// ignoring case.
    private static let secretWords: NSRegularExpression = {
        let words = [
            "passwords?", "passcodes?", "passwd", "pwd", "pin(?: ?code| number)?s?", "api[ -]?keys?", "keys?",
            "secrets?", "tokens?", "otp", "2fa", "mfa", "one[- ]time (?:code|password)", "verification codes?",
            "security codes?", "auth(?:entication)? codes?", "login codes?", "sign[- ]in codes?", "cvv", "cvc",
            "credit cards?", "card numbers?", "ssn", "social security", "seed phrase", "recovery phrase",
            "private key", "credentials?",
        ]
        // The pattern is a constant; a failure here is a programming error.
        return try! NSRegularExpression(
            pattern: #"(?<![A-Za-z0-9])(?:"# + words.joined(separator: "|") + #")(?![A-Za-z0-9])"#,
            options: [.caseInsensitive])
    }()

    /// The same in Chinese (no word boundaries there).
    private static let secretChinese = [
        "密码", "口令", "验证码", "校验码", "动态码", "安全码", "密钥", "秘钥", "私钥", "令牌", "卡号", "身份证", "助记词",
        "支付码", "授权码",
    ]

    /// Starts of well-known key and token formats.
    private static let keyPrefixes = ["sk-", "sk_", "pk_", "rk_", "ghp_", "gho_", "ghs_", "github_pat_", "xox", "akia", "aiza", "glpat-", "ya29."]

    static func mentionsSecret(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        if secretWords.firstMatch(in: text, range: range) != nil { return true }
        if secretChinese.contains(where: text.contains) { return true }
        if hasLongDigitRun(text) { return true }
        return tokens(text).contains(where: looksSecret)
    }

    /// Runs of characters that keys are made of (letters, digits and
    /// `-_./+=`), so a key glued to Chinese text is still found.
    static func tokens(_ text: String) -> [String] {
        var out: [String] = []
        var current = String.UnicodeScalarView()
        for c in text.unicodeScalars {
            if c.isASCII, CharacterSet.alphanumerics.contains(c) || "-_./+=".unicodeScalars.contains(c) {
                current.append(c)
            } else if !current.isEmpty {
                out.append(String(current))
                current = String.UnicodeScalarView()
            }
        }
        if !current.isEmpty { out.append(String(current)) }
        return out
    }

    /// A long mix of letters and digits (Freefall's rule), or a known key
    /// format.
    static func looksSecret(_ token: String) -> Bool {
        let core = token.trimmingCharacters(in: CharacterSet(charactersIn: "-_./+="))
        let lower = core.lowercased()
        if core.count >= 12, keyPrefixes.contains(where: lower.hasPrefix) { return true }
        guard core.count >= 20 else { return false }
        return core.contains(where: \.isNumber) && core.contains(where: \.isLetter)
    }

    /// Twelve or more digits in a row, spaces and dashes between them
    /// allowed: a card or account number.
    static func hasLongDigitRun(_ text: String) -> Bool {
        var run = 0
        for c in text.unicodeScalars {
            if c.isASCII, CharacterSet.decimalDigits.contains(c) {
                run += 1
                if run >= 12 { return true }
            } else if c == " " || c == "-" {
                continue
            } else {
                run = 0
            }
        }
        return false
    }

    // MARK: stated preferences

    /// Starts that mark a preference; the rest of the clause is the preference.
    private static let strippedStarts = [
        "please remember that ", "please remember: ", "please remember ", "remember that ", "remember: ",
        "remember ", "请记住", "记住",
    ]

    /// Starts that mark a preference kept with its start ("I prefer dark mode").
    private static let keptStarts = [
        "i prefer ", "i always ", "i never ", "i like ", "i use ", "call me ", "always ", "never ", "my name is ",
        "from now on ", "don't ever ", "do not ever ",
        "我喜欢", "我习惯", "以后都", "以后一律", "总是", "不要再", "叫我", "我叫",
    ]

    /// The preference a request states ("remember that I use Arc", "以后都用
    /// 中文回复"), or nil. Each clause is checked, so "打开邮件，以后都用
    /// Outlook" gives "以后都用 Outlook".
    static func statedPreference(in text: String) -> String? {
        for clause in clauses(text) {
            let lower = clause.lowercased()
            for start in strippedStarts where lower.hasPrefix(start) {
                let rest = String(clause.unicodeScalars.dropFirst(start.unicodeScalars.count))
                    .trimmingCharacters(in: separators)
                if !rest.isEmpty { return rest }
            }
            for start in keptStarts where lower.hasPrefix(start) && clause.count > start.count {
                return clause
            }
        }
        return nil
    }

    private static let separators = CharacterSet(charactersIn: " \t:：,，、").union(.whitespacesAndNewlines)

    /// The request cut at sentence and comma marks. A full stop splits only
    /// before a space or at the end, so "Mail.app" stays whole.
    static func clauses(_ text: String) -> [String] {
        let marks: Set<Unicode.Scalar> = ["，", ",", "。", "！", "!", "？", "?", "；", ";", "\n", "\r"]
        let scalars = Array(text.unicodeScalars)
        var out: [String] = []
        var current = String.UnicodeScalarView()
        func flush() {
            let s = String(current).trimmingCharacters(in: .whitespacesAndNewlines)
            if !s.isEmpty { out.append(s) }
            current = String.UnicodeScalarView()
        }
        for (i, c) in scalars.enumerated() {
            if marks.contains(c) {
                flush()
            } else if c == ".", i + 1 == scalars.count || CharacterSet.whitespacesAndNewlines.contains(scalars[i + 1]) {
                flush()
            } else {
                current.append(c)
            }
        }
        flush()
        return out
    }
}
