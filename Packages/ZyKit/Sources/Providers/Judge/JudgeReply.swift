// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import Foundation

/// Why the fast judge gave no result. Every case means the same to the
/// caller: there is no answer, so the safety gate asks the user, the
/// completion check leaves the task unverified, and the plan check plans
/// again. The case only says why, for the log.
public enum JudgeFailure: Error, Hashable, Sendable {
    /// No complete answer within the question's time limit.
    case timedOut
    /// The model declined to answer.
    case refused
    /// The reply is not one JSON object with a score from 0 to 1.
    case badReply
    /// The reply stopped before the model said it was finished.
    case truncated
    /// The request failed; the provider error's kind code (`network`, `unauthorized`, ...).
    case provider(String)
    /// Any other error from the planner.
    case failed

    /// A short code for logs and tests.
    public var code: String {
        switch self {
        case .timedOut: "timed_out"
        case .refused: "refused"
        case .badReply: "bad_reply"
        case .truncated: "truncated"
        case .provider(let kind): "provider_" + kind
        case .failed: "failed"
        }
    }
}

/// Reads the judge's reply text.
///
/// The reply must hold exactly one JSON object with a `score` that is a JSON
/// number from 0 to 1 (not a string, not a flag, not out of range). Code
/// fences and words around the object are tolerated, two scored objects are
/// not. For risk questions `kind` is read case-insensitively; a missing,
/// unknown or non-string kind counts as `other`, which the safety rules treat
/// as unknown. Anything else is no result: never a guessed score.
enum JudgeReply {
    /// Replies longer than this are not a judge answer.
    static let maxChars = 8000

    static func parse(_ text: String, question: JudgeQuestion) throws(JudgeFailure) -> JudgeAnswer {
        let body = stripFences(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !body.isEmpty, body.count <= maxChars else { throw .badReply }
        let objects: [[String: Any]]
        if let whole = try? JSONSerialization.jsonObject(with: Data(body.utf8), options: [.fragmentsAllowed]) {
            // Valid JSON on its own: it must be the object itself, not an
            // array or a bare number holding one.
            guard let object = whole as? [String: Any] else { throw .badReply }
            objects = [object]
        } else {
            objects = jsonObjects(in: body)
        }
        if objects.isEmpty {
            throw looksLikeRefusal(body) ? .refused : .badReply
        }
        if objects.contains(where: { isRefusal($0) }) { throw .refused }
        let scored = objects.filter { $0["score"] != nil }
        guard scored.count == 1, let object = scored.first, let score = number(object["score"]) else {
            throw .badReply
        }
        guard score.isFinite, (0...1).contains(score) else { throw .badReply }
        switch question {
        case .risk: return JudgeAnswer(score: score, kind: kind(object["kind"]))
        case .done, .planStillValid: return JudgeAnswer(score: score)
        }
    }

    /// `kind` as a risk kind; anything that is not a known kind is `other`.
    static func kind(_ value: Any?) -> RiskKind {
        guard let s = value as? String else { return .other }
        return RiskKind(rawValue: s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) ?? .other
    }

    /// A JSON number, never a flag or a string.
    static func number(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        return n.doubleValue
    }

    /// An object that carries a refusal instead of (or beside) an answer.
    static func isRefusal(_ object: [String: Any]) -> Bool {
        guard let value = object["refusal"] else { return false }
        if value is NSNull { return false }
        if let s = value as? String { return !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return true
    }

    /// Plain text that declines rather than answers. Only used when the
    /// reply holds no JSON at all, so it changes the log code, not the outcome.
    static func looksLikeRefusal(_ text: String) -> Bool {
        let lower = text.lowercased()
        return refusalOpenings.contains { lower.contains($0) }
    }

    static let refusalOpenings = [
        "i can't", "i cannot", "i can’t", "i won't", "i won’t", "i'm sorry", "i’m sorry", "i am sorry",
        "i'm unable", "i’m unable", "i am unable", "unable to help", "unable to assist",
    ]

    /// `text` without a surrounding Markdown code fence.
    static func stripFences(_ text: String) -> String {
        guard text.hasPrefix("```") else { return text }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        lines.removeFirst()
        if let last = lines.last, last.trimmingCharacters(in: .whitespaces) == "```" { lines.removeLast() }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Every top-level `{...}` in `text` that parses as a JSON object, in
    /// order. Braces inside JSON strings do not count, and an object inside
    /// a JSON array is not top-level.
    static func jsonObjects(in text: String) -> [[String: Any]] {
        var out: [[String: Any]] = []
        let scalars = Array(text.unicodeScalars)
        var depth = 0
        var start: Int?
        var inString = false
        var escaped = false
        for (i, c) in scalars.enumerated() {
            if inString {
                if escaped {
                    escaped = false
                } else if c == "\\" {
                    escaped = true
                } else if c == "\"" {
                    inString = false
                }
                continue
            }
            switch c {
            case "\"" where depth > 0:
                inString = true
            case "{", "[":
                if depth == 0, c == "{" { start = i }
                depth += 1
            case "]" where depth > 0:
                depth -= 1
                if depth == 0 { start = nil }
            case "}" where depth > 0:
                depth -= 1
                if depth == 0, let s = start {
                    var piece = String.UnicodeScalarView()
                    piece.append(contentsOf: scalars[s...i])
                    if let data = String(piece).data(using: .utf8),
                        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                    {
                        out.append(object)
                    }
                    start = nil
                }
            default:
                break
            }
        }
        return out
    }
}
