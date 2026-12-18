import Foundation

/// One value in a log entry.
///
/// The local log keeps state changes, command kinds, result codes, timings,
/// model names, token usage and error codes. It never keeps typed text,
/// element names or values, request text, model replies, addresses, window
/// titles, keys or tokens. So a value is a number, a flag or a short code;
/// text is logged only as its length (`length(of:)`), and a code that does
/// not look like an identifier is replaced by `LogValue.redacted`.
public enum LogValue: Hashable, Sendable {
    case int(Int)
    case double(Double)
    case bool(Bool)
    /// A short identifier: a state, a verb, a result or error code, a model
    /// name. Checked by `LogSafety.code` when written.
    case code(String)

    /// What a value that may not be logged is replaced with.
    public static let redacted = "redacted"

    /// The length of `text` in characters; the text itself is never logged.
    public static func length(of text: String) -> LogValue { .int(text.count) }

    /// A duration in whole milliseconds.
    public static func ms(_ seconds: Double) -> LogValue { .int(Int((seconds * 1000).rounded())) }

    /// The value as JSON, with codes checked.
    var json: String {
        switch self {
        case .int(let i): return String(i)
        case .double(let d): return d.isFinite ? String(format: "%.3f", d) : "null"
        case .bool(let b): return b ? "true" : "false"
        // Safe codes contain no quote, backslash or control character.
        case .code(let s): return "\"\(LogSafety.code(s))\""
        }
    }
}

/// The checks every logged name and value goes through.
public enum LogSafety {
    /// `raw` when it is a safe code, otherwise `LogValue.redacted`.
    ///
    /// A safe code is at most 64 ASCII characters of letters, digits and
    /// `_ . : -`, made of short parts: digits only (at most 10, so no card or
    /// phone numbers), letters only (at most 24, at most 3 capitals), or a
    /// mix of both of at most 6 characters (`gpt-4o`, `o3`). Spaces, quotes,
    /// slashes and anything outside ASCII are never safe, so sentences,
    /// addresses, file paths and CJK text are dropped. Random key and token
    /// strings fail the part rules, and strings that start like a known key
    /// or token are refused outright.
    public static func code(_ raw: String) -> String {
        isSafeCode(raw) ? raw : LogValue.redacted
    }

    public static func isSafeCode(_ raw: String) -> Bool {
        guard !raw.isEmpty, raw.utf8.count <= 64 else { return false }
        let lower = raw.lowercased()
        if secretPrefixes.contains(where: { lower.hasPrefix($0) }) { return false }
        var part: [UInt8] = []
        for byte in raw.utf8 {
            switch byte {
            case UInt8(ascii: "_"), UInt8(ascii: "."), UInt8(ascii: ":"), UInt8(ascii: "-"):
                guard safePart(part) else { return false }
                part.removeAll(keepingCapacity: true)
            case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "a")...UInt8(ascii: "z"),
                UInt8(ascii: "A")...UInt8(ascii: "Z"):
                part.append(byte)
            default:
                return false
            }
        }
        return safePart(part)
    }

    private static func safePart(_ part: [UInt8]) -> Bool {
        if part.isEmpty { return true }
        let digits = part.filter { $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }.count
        let capitals = part.filter { $0 >= UInt8(ascii: "A") && $0 <= UInt8(ascii: "Z") }.count
        if digits == part.count { return part.count <= 10 }
        if digits == 0 { return part.count <= 24 && capitals <= 3 }
        return part.count <= 6
    }

    /// Starts of API keys and tokens (lowercased): never logged even when
    /// they would pass the part rules.
    static let secretPrefixes = ["sk-", "sk_", "rk-", "pk-", "aiza", "bearer", "eyj", "ghp_", "gho_", "xox", "ya29."]

    /// A field name: lowercase letters, digits and `_`, starting with a
    /// letter, at most 32 characters; nil when it is not one (the field is
    /// dropped).
    public static func fieldName(_ raw: String) -> String? {
        guard let first = raw.utf8.first, first >= UInt8(ascii: "a"), first <= UInt8(ascii: "z"), raw.utf8.count <= 32,
            raw.utf8.allSatisfy({ ($0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "z")) || ($0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9")) || $0 == UInt8(ascii: "_") })
        else { return nil }
        return raw
    }

    /// Which rule or judge decided, without the details some rules append
    /// (they can quote element names or typed text): the leading
    /// `word:word` parts only, for example `fast_lane` from
    /// `fast_lane: focuses "Search"`.
    public static func decisionSource(_ raw: String) -> String {
        var kept: [Substring] = []
        for part in raw.split(separator: ":", omittingEmptySubsequences: false) {
            guard let name = fieldName(String(part)) else { break }
            kept.append(Substring(name))
        }
        return kept.isEmpty ? LogValue.redacted : kept.joined(separator: ":")
    }
}
