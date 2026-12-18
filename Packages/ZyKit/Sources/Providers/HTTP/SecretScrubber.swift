// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// Removes credentials from text a vendor wrote about a failed request
/// before anyone sees it. Gateways sometimes echo the request back: the key
/// in a `?key=` query, an `Authorization: Bearer ...` header, or the bare key
/// in a message. Known key and token shapes, labelled values and long
/// random-looking runs become `[redacted]`; words, paths, model names, UUIDs
/// and request ids (`req_...`) stay so the error is still useful.
public enum SecretScrubber {
    public static let mark = "[redacted]"
    /// Only this much of a text is looked at; the rest is dropped.
    static let maxScan = 16 * 1024

    /// `text` scrubbed, then cut to `limit` characters. Scrubbing comes
    /// first so a key is never left half visible at the cut.
    public static func scrub(_ text: String, limit: Int = 200) -> String {
        var out = String(text.prefix(maxScan))
        out = scrubURLCredentials(out)
        for (pattern, template) in patterns {
            out = pattern.stringByReplacingMatches(
                in: out, range: NSRange(out.startIndex..., in: out), withTemplate: template)
        }
        out = scrubKeyishRuns(out)
        out = out.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
        if out.count > limit { out = String(out.prefix(limit)) }
        return out
    }

    private static let authSchemes =
        #"(?:Token|ApiKey|API-Key|OAuth|Digest|Negotiate|Hawk|Mutual|HOBA|MAC|HMAC|AWS4-HMAC-SHA256|SCRAM-SHA-[0-9]+)"#

    private static func regex(_ pattern: String, caseInsensitive: Bool = true) -> NSRegularExpression {
        // The patterns are constants; a typo is caught by the tests.
        try! NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : [])
    }

    /// Pattern and replacement template, applied in order.
    private static let patterns: [(NSRegularExpression, String)] = [
        // Authorization: Bearer <token>, Basic <token>
        (regex(#"\b(Bearer|Basic)\s+[A-Za-z0-9._~+/=\-]{6,}"#), "$1 \(mark)"),
        // Authorization: <scheme> <token>: keep the scheme word, drop the token.
        (regex(#"(authorization"?\s*[:=]\s*"?"# + authSchemes + #"\s+)[^\s"',;&}]{6,}"#), "$1\(mark)"),
        // Authorization: an unknown scheme cannot be told from the token: drop the whole value.
        (
            regex(#"(authorization"?\s*[:=]\s*"?)(?!\s*(?:(?:Bearer|Basic)|"# + authSchemes + #")\b)[^\r\n"']+"#),
            "$1\(mark)"
        ),
        // ?key=... &api_key=... &access_token=... and URL signatures.
        (
            regex(
                #"([?&;](?:key|api[_-]?key|apikey|access[_-]?token|token|secret|sig|signature"#
                    + #"|x-amz-signature|x-amz-security-token|x-amz-credential|x-goog-signature|x-goog-credential)=)"#
                    + #"[^&\s"'<>]+"#),
            "$1\(mark)"
        ),
        // api-key: ..., x-api-key=..., "api_key": "...", "access_token": "..."
        (
            regex(
                #"((?:x-goog-api-key|x-api-key|api[_-]?key|access[_-]?token|refresh[_-]?token|id[_-]?token|client[_-]?secret|password)"?\s*[:=]\s*"?)"#
                    + #"(?!Bearer\b|Basic\b|"# + authSchemes + #"\b)[^\s"',;&}]{6,}"#),
            "$1\(mark)"
        ),
        // Signature=..., Azure connection-string secrets.
        (
            regex(#"(\b(?:signature|accountkey|sharedaccesskey|sharedaccesssignature)"?\s*=\s*"?)[^\s"',;&}]{6,}"#),
            "$1\(mark)"
        ),
        // sk-..., sk-proj-..., sk-or-v1-..., sk-ant-...
        (regex(#"\bsk-[A-Za-z0-9_\-]{8,}"#, caseInsensitive: false), mark),
        // Slack tokens.
        (regex(#"\bxox[abposr]-[A-Za-z0-9\-]{8,}"#, caseInsensitive: false), mark),
        // Vercel AI Gateway keys.
        (regex(#"\bvck_[A-Za-z0-9_\-]{16,}"#, caseInsensitive: false), mark),
        // Google API keys.
        (regex(#"\bAIza[0-9A-Za-z_\-]{30,}"#, caseInsensitive: false), mark),
        // GitHub tokens.
        (regex(#"\bgh[pousr]_[A-Za-z0-9]{16,}"#, caseInsensitive: false), mark),
        // JWTs (ID and access tokens): three base64url parts, the first `eyJ...`.
        (regex(#"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{4,}\.[A-Za-z0-9_-]{4,}"#, caseInsensitive: false), mark),
        // A JWT cut short still starts like one.
        (regex(#"\beyJ[A-Za-z0-9_\-]{16,}"#, caseInsensitive: false), mark),
    ]

    /// `user:password@` in an address: from the first `://` to the last `@`
    /// of a run without white space; the host stays readable.
    static func scrubURLCredentials(_ text: String) -> String {
        guard text.contains("://") else { return text }
        var pieces: [String] = []
        var token = ""
        func flush() {
            if !token.isEmpty, let scheme = token.range(of: "://"), let at = token.range(of: "@", options: .backwards),
                at.lowerBound > scheme.upperBound
            {
                pieces.append(String(token[..<scheme.upperBound]) + mark + String(token[at.lowerBound...]))
            } else {
                pieces.append(token)
            }
            token = ""
        }
        for c in text {
            if c.isWhitespace {
                flush()
                pieces.append(String(c))
            } else {
                token.append(c)
            }
        }
        flush()
        return pieces.joined()
    }

    // MARK: key-like runs of no known shape

    /// A run of key characters (or one with a `****` mask in it).
    private static let keyishRun = regex(
        #"(?<![A-Za-z0-9_\-*+/=])[A-Za-z0-9_\-*+/=]{12,}(?![A-Za-z0-9_\-*+/=])"#, caseInsensitive: false)
    /// Ids a user quotes to a vendor's support: kept.
    private static let supportID = regex(#"^(?:req_|gen-|resp_|msg_)[A-Za-z0-9]"#)
    /// A value right after one of these labels is a request or trace id.
    private static let idLabel = regex(
        #"\b(?:request[\s_-]?id|cf[\s_-]?ray|trace[\s_-]?id|trace|correlation[\s_-]?id)["']?\s*(?:[:=]|is)?\s*["'`(]?\s*$"#)

    static func scrubKeyishRuns(_ text: String) -> String {
        let ns = text as NSString
        var out = ""
        var last = 0
        for match in keyishRun.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let run = ns.substring(with: match.range)
            let beforeStart = max(0, match.range.location - 40)
            let before = ns.substring(with: NSRange(location: beforeStart, length: match.range.location - beforeStart))
            out += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            out += isSecretRun(run, before: before) ? mark : run
            last = match.range.location + match.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    static func isSecretRun(_ run: String, before: String) -> Bool {
        if supportID.firstMatch(in: run, range: NSRange(run.startIndex..., in: run)) != nil { return false }
        if idLabel.firstMatch(in: before, range: NSRange(before.startIndex..., in: before)) != nil { return false }
        if run.contains("****"), run.contains(where: { $0.isLetter || $0.isNumber }) { return true }
        let parts = run.split(whereSeparator: { "-_*+/=".contains($0) }).map(String.init)
        if parts.contains(where: looksRandom) { return true }
        if run.contains(where: { "+/=".contains($0) }), looksBase64(run) { return true }
        return false
    }

    /// A long piece with letters and digits mixed and many distinct
    /// characters, like the random part of a key. Words, numbers, dates,
    /// UUID groups and model-name parts never are.
    static func looksRandom(_ piece: String) -> Bool {
        guard piece.count >= 16 else { return false }
        let digits = piece.filter(\.isNumber).count
        let letters = piece.filter(\.isLetter).count
        return digits >= 2 && letters >= 2 && Set(piece).count >= 10
    }

    /// A run with `+`, `/` or `=` that reads as one base64 secret: random
    /// letters and digits whose kind changes often.
    static func looksBase64(_ run: String) -> Bool {
        let compact = run.filter { $0.isLetter || $0.isNumber }
        guard compact.count >= 20, looksRandom(compact) else { return false }
        let kinds = compact.map { $0.isNumber ? 0 : ($0.isUppercase ? 1 : 2) }
        let switches = zip(kinds, kinds.dropFirst()).filter { $0 != $1 }.count
        return Double(switches) >= 0.3 * Double(compact.count)
    }
}
