import Foundation

/// Hides what History must not keep from the text it does keep (the request
/// and the task's summary): passwords, PINs and one-time codes the user
/// spoke along with the request, API keys and tokens, and card numbers.
///
/// Errs on the side of hiding: a word that follows "password", "验证码" and
/// the like in the same clause is hidden when it reads like a value (after
/// "is", ":", "=", "to", "是", "为" ..., or when it has digits, symbols or
/// mixed case), and so is any word that looks like a key or token wherever
/// it appears. A hidden part becomes `mask`; the record is then marked
/// redacted and is not offered for "Run again".
public enum HistoryRedaction {
    public static let mask = "•••"
    /// Longest request kept, in characters.
    public static let requestLimit = 2000
    /// Longest summary kept, in characters.
    public static let summaryLimit = 500

    /// `text` with secrets replaced by `mask`, as one line of at most
    /// `limit` characters; `redacted` tells whether anything was hidden.
    public static func redact(_ text: String, limit: Int = requestLimit) -> (text: String, redacted: Bool) {
        var hidden = false
        var s = maskCardNumbers(clean(text, limit: .max), &hidden)
        s = maskWords(s, &hidden)
        s = maskChinese(s, &hidden)
        return (clean(s, limit: limit), hidden)
    }

    /// One line: control and format characters and line breaks become
    /// spaces, runs of spaces become one, at most `limit` characters.
    public static func clean(_ text: String, limit: Int) -> String {
        var out = ""
        var space = false
        for c in text.unicodeScalars {
            let cat = c.properties.generalCategory
            if c.properties.isWhitespace || cat == .control || cat == .format || cat == .lineSeparator
                || cat == .paragraphSeparator
            {
                space = !out.isEmpty
                continue
            }
            if space { out.append(" ") }
            space = false
            out.unicodeScalars.append(c)
        }
        guard out.count > limit else { return out }
        return String(out.prefix(max(0, limit - 1))) + "…"
    }

    // MARK: - Words that name a secret

    /// One word that names a secret (compared lowercased, without
    /// surrounding punctuation).
    static let secretWords: Set<String> = [
        "password", "passwords", "passwd", "passcode", "passphrase", "pin", "otp", "totp", "2fa", "apikey", "api_key",
        "api-key", "token", "secret", "credential", "credentials",
    ]
    /// Two words that name a secret ("api key", "verification code").
    static let secretPairs: Set<String> = [
        "api key", "access key", "secret key", "private key", "license key", "product key", "recovery key",
        "recovery code", "backup code", "verification code", "security code", "one-time code", "login code",
        "auth code", "access token", "bearer token", "pin code", "sms code", "2fa code",
    ]
    /// Words after a secret's name that introduce its value.
    static let connectors: Set<String> = ["is", "was", "are", "=", ":", "to", "as", "be", "of"]
    /// Words that start a new clause: the value ends before them.
    static let clauseWords: Set<String> = ["and", "then", "but", "after", "before", "also", "&"]

    /// Starts of API keys and tokens (lowercased).
    static let keyPrefixes = [
        "sk-", "sk_", "rk-", "rk_", "pk-", "pk_", "aiza", "eyj", "ghp_", "gho_", "ghs_", "ghu_", "github_pat_", "xox",
        "ya29.", "glpat-", "hf_", "akia",
    ]

    /// Whether `word` (without surrounding punctuation) looks like a key,
    /// token or other generated secret: a known key prefix, or a long run
    /// of letters and digits mixed.
    static func looksLikeKey(_ word: String) -> Bool {
        let lower = word.lowercased()
        if word.count >= 12, keyPrefixes.contains(where: { lower.hasPrefix($0) }) { return true }
        guard word.count >= 20, word.unicodeScalars.allSatisfy(\.isASCII) else { return false }
        if word.contains("://") || word.hasPrefix("www.") { return false }
        let letters = word.unicodeScalars.contains { CharacterSet.letters.contains($0) }
        let digits = word.unicodeScalars.contains { CharacterSet.decimalDigits.contains($0) }
        let spaces = word.contains("/") && word.contains(".")
        return letters && digits && !spaces
    }

    /// Whether `word` reads like a value someone typed: digits, symbols
    /// other than an ending stop, or capitals after the first letter.
    static func looksLikeValue(_ word: String) -> Bool {
        guard word.count >= 3 else { return false }
        let scalars = Array(word.unicodeScalars)
        if scalars.contains(where: { CharacterSet.decimalDigits.contains($0) }) { return true }
        if scalars.contains(where: { !CharacterSet.letters.contains($0) && $0 != "'" && $0 != "’" && $0 != "-" }) {
            return true
        }
        return scalars.dropFirst().contains { CharacterSet.uppercaseLetters.contains($0) }
    }

    /// Punctuation that may wrap a word ("hunter2", (code), 'x').
    static let wrapping = CharacterSet(charactersIn: "\"'“”‘’«»()[]{}<>")
    /// Punctuation that ends a clause.
    static let clauseEnd = CharacterSet(charactersIn: ".,;!?，。；！？、")

    /// The English rules, word by word.
    static func maskWords(_ text: String, _ hidden: inout Bool) -> String {
        let words = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        var out: [String] = []
        var i = 0
        while i < words.count {
            let word = words[i]
            let core = strip(word)
            let lower = core.lowercased()
            // A key or token, anywhere.
            if looksLikeKey(core) {
                out.append(replacing(core, in: word))
                hidden = true
                i += 1
                continue
            }
            // "password=hunter2", "pin:1234": the value is attached.
            if let attached = attachedValue(lower) {
                let keep = word.prefix(word.count - attached)
                out.append(String(keep) + mask)
                hidden = true
                i += 1
                continue
            }
            let pair = out.last.map { strip($0).lowercased() + " " + lower }
            let names = secretWords.contains(lower) || pair.map(secretPairs.contains) == true
            out.append(word)
            i += 1
            guard names, !endsClause(word) else { continue }
            // The words after the secret's name, to the end of the clause.
            var span: [String] = []
            var strong = word.hasSuffix(":") || word.hasSuffix("=")
            var j = i
            while j < words.count {
                let w = words[j]
                let wl = strip(w).lowercased()
                if clauseWords.contains(wl) { break }
                if span.isEmpty, secretPairs.contains(lower + " " + wl) {
                    // "pin code is ...": the name goes on.
                    break
                }
                span.append(w)
                if connectors.contains(wl) { strong = true }
                j += 1
                if endsClause(w) { break }
            }
            guard !span.isEmpty else { continue }
            let values = span.filter { !connectors.contains(strip($0).lowercased()) }
            guard strong ? !values.isEmpty : values.contains(where: { looksLikeValue(strip($0)) }) else { continue }
            // Keep the connectors before the value ("is"), hide the rest.
            var lead: [String] = []
            for w in span {
                guard connectors.contains(strip(w).lowercased()), lead.count < 2 else { break }
                lead.append(w)
            }
            out += lead
            let last = span[span.count - 1]
            let tail = String(last.unicodeScalars.reversed().prefix { clauseEnd.contains($0) }.reversed().map(Character.init))
            out.append(mask + tail)
            hidden = true
            i = j
        }
        return out.joined(separator: " ")
    }

    /// The length of a value attached with `=` or `:` to a secret's name in
    /// one word ("password=abc"), or nil.
    static func attachedValue(_ lower: String) -> Int? {
        for sep in ["=", ":"] {
            guard let r = lower.range(of: sep) else { continue }
            let name = String(lower[..<r.lowerBound])
            let value = lower[r.upperBound...]
            guard !value.isEmpty, secretWords.contains(name) || secretPairs.contains(name.replacingOccurrences(of: "_", with: " "))
            else { continue }
            return value.count
        }
        return nil
    }

    static func strip(_ word: String) -> String {
        word.trimmingCharacters(in: wrapping.union(clauseEnd)).trimmingCharacters(in: CharacterSet(charactersIn: ":="))
    }

    static func endsClause(_ word: String) -> Bool {
        guard let last = word.unicodeScalars.last else { return false }
        return clauseEnd.contains(last)
    }

    /// `word` with `core` replaced by the mask, keeping what wrapped it.
    static func replacing(_ core: String, in word: String) -> String {
        guard let r = word.range(of: core) else { return mask }
        return word.replacingCharacters(in: r, with: mask)
    }

    // MARK: - Chinese

    /// Names of secrets in Chinese; a longer name is tried first.
    static let chineseNames = ["支付密码", "登录密码", "验证码", "动态码", "校验码", "安全码", "密码", "口令", "密钥", "秘钥", "PIN码", "pin码"]
    /// Words that introduce the value.
    static let chineseConnectors = ["是", "为", "：", ":", "=", "＝", "设为", "改成", "改为", "填"]
    /// Words that start the next clause.
    static let chineseClauseWords = ["然后", "再", "并且", "接着", "之后"]

    /// After a Chinese secret name: the value (introduced by 是, 为, ：...
    /// or written right after in Latin letters and digits) up to the end
    /// of the clause.
    static func maskChinese(_ text: String, _ hidden: inout Bool) -> String {
        let chars = Array(text)
        var out = ""
        var i = 0
        while i < chars.count {
            guard let name = chineseNames.first(where: { starts(chars, at: i, with: $0) }) else {
                out.append(chars[i])
                i += 1
                continue
            }
            out += name
            i += name.count
            var j = i
            while j < chars.count, chars[j] == " " { j += 1 }
            var introduced = false
            if let c = chineseConnectors.first(where: { starts(chars, at: j, with: $0) }) {
                introduced = true
                out += String(chars[i..<j]) + c
                j += c.count
                while j < chars.count, chars[j] == " " { j += 1 }
                i = j
            }
            var end = j
            while end < chars.count {
                let ch = chars[end]
                if ch.unicodeScalars.allSatisfy(clauseEnd.contains) || ch == " " { break }
                if chineseClauseWords.contains(where: { starts(chars, at: end, with: $0) }) { break }
                // Without 是/为, only a Latin value written right after counts.
                if !introduced, !ch.isASCII || !(ch.isLetter || ch.isNumber || "-_!@#$%^&*+".contains(ch)) { break }
                end += 1
            }
            if end > j, introduced || end - j >= 3 {
                if !introduced { out += String(chars[i..<j]) }
                out += mask
                hidden = true
                i = end
            } else if introduced {
                // Nothing after 是: keep going from there.
                continue
            }
        }
        return out
    }

    static func starts(_ chars: [Character], at i: Int, with word: String) -> Bool {
        let w = Array(word)
        guard i + w.count <= chars.count else { return false }
        return Array(chars[i..<i + w.count]) == w
    }

    // MARK: - Card numbers

    /// 13 to 19 digits in a row, optionally grouped by spaces or dashes.
    static let cardNumber = try? NSRegularExpression(pattern: #"(?<![0-9])(?:[0-9][ -]?){12,18}[0-9](?![0-9])"#)

    static func maskCardNumbers(_ text: String, _ hidden: inout Bool) -> String {
        guard let re = cardNumber else { return text }
        let range = NSRange(text.startIndex..., in: text)
        guard re.firstMatch(in: text, range: range) != nil else { return text }
        hidden = true
        return re.stringByReplacingMatches(in: text, range: range, withTemplate: mask)
    }
}
