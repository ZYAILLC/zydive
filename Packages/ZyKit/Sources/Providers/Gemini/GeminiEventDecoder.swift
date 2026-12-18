// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import Foundation

/// Reads the Gemini `streamGenerateContent?alt=sse` event stream.
///
/// Every event is one `GenerateContentResponse`. The protocol has no
/// separate completion event: the reply is whole when the first candidate
/// carries `finishReason: "STOP"`.
///
/// - `candidates[0].content.parts[].text`: a piece of the reply. Parts
///   marked `thought` (thought summaries) are skipped; so are function
///   calls and other part kinds.
/// - `usageMetadata`: kept, and passed on with the completion (the last
///   value wins; Gemini repeats it as the reply grows).
/// - `finishReason`: `STOP` completes. `MAX_TOKENS` and `CONTINUATION` mean
///   the reply was cut short (`.truncated`). Safety and policy stops
///   (`SAFETY`, `RECITATION`, `BLOCKLIST`, `PROHIBITED_CONTENT`, `SPII`,
///   image variants and the like) are `.refused`. Everything else
///   (`MALFORMED_RESPONSE`, `MISSING_THOUGHT_SIGNATURE`, `OTHER`, tool-call
///   problems, unknown values) is `.badReply`.
/// - `promptFeedback.blockReason`: the prompt itself was blocked (`.refused`).
/// - `error`: an error reported inside the stream, classified like an HTTP
///   error body (`GeminiErrors`).
public struct GeminiEventDecoder: StreamEventDecoder {
    private var usage: TokenUsage?
    /// A cut-short reply whose last event still carried text: the text is
    /// passed on first, and the failure is raised at the next event (or by
    /// the stream ending without a completion, which is `.truncated` too).
    private var pendingFailure: ProviderError?

    public init() {}

    public mutating func decode(_ event: ServerSentEvent) throws -> [StreamStep] {
        if let pendingFailure { throw pendingFailure }
        let data = event.data.trimmingCharacters(in: .whitespacesAndNewlines)
        if data.isEmpty || data == "[DONE]" { return [] }
        let any = try? JSONSerialization.jsonObject(with: Data(data.utf8))
        // Without `alt=sse` the reply is one JSON array of responses; accept it too.
        let objects: [[String: Any]]
        if let object = any as? [String: Any] {
            objects = [object]
        } else if let list = any as? [Any], list.allSatisfy({ $0 is [String: Any] }) {
            objects = list.compactMap { $0 as? [String: Any] }
        } else {
            throw ProviderError(.badReply, code: "event_not_json")
        }
        var steps: [StreamStep] = []
        for object in objects {
            let more = try decode(object)
            steps += more
            if more.last == .completed { break }
        }
        return steps
    }

    private mutating func decode(_ object: [String: Any]) throws -> [StreamStep] {
        if object["error"] != nil {
            throw GeminiErrors.streamed(object)
        }
        if let usage = Self.usage(object["usageMetadata"] as? [String: Any]) { self.usage = usage }
        if let feedback = object["promptFeedback"] as? [String: Any], let reason = feedback["blockReason"] as? String,
            reason != "BLOCK_REASON_UNSPECIFIED"
        {
            throw ProviderError(.refused, code: "prompt_blocked_" + reason.lowercased())
        }
        guard let candidate = (object["candidates"] as? [Any])?.first as? [String: Any] else { return [] }
        var steps: [StreamStep] = []
        let parts = (candidate["content"] as? [String: Any])?["parts"] as? [Any] ?? []
        for case let part as [String: Any] in parts {
            if part["thought"] as? Bool == true { continue }
            if let text = part["text"] as? String, !text.isEmpty { steps.append(.text(text)) }
        }
        guard let reason = candidate["finishReason"] as? String, reason != "FINISH_REASON_UNSPECIFIED" else {
            return steps
        }
        switch Self.outcome(of: reason) {
        case .completed:
            if let usage { steps.append(.usage(usage)) }
            steps.append(.completed)
            return steps
        case .failed(let failure):
            // Text in the event that ends a cut-short reply is still part of
            // the reply; the words around a refusal are not kept.
            if failure.kind == .truncated, !steps.isEmpty {
                pendingFailure = failure
                return steps
            }
            throw failure
        }
    }

    enum Outcome: Equatable {
        case completed
        case failed(ProviderError)
    }

    /// What a candidate's `finishReason` means.
    static func outcome(of reason: String) -> Outcome {
        let code = reason.lowercased()
        switch reason {
        case "STOP":
            return .completed
        case "MAX_TOKENS", "CONTINUATION":
            return .failed(ProviderError(.truncated, code: code))
        case "SAFETY", "RECITATION", "LANGUAGE", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII", "IMAGE_SAFETY",
            "IMAGE_PROHIBITED_CONTENT", "IMAGE_RECITATION", "PUP_LIMITED_DISABLED", "ESCALATION":
            return .failed(ProviderError(.refused, code: code))
        default:
            return .failed(ProviderError(.badReply, code: code))
        }
    }

    /// `promptTokenCount`, `candidatesTokenCount` plus `thoughtsTokenCount`
    /// (thinking is billed as output), `cachedContentTokenCount`.
    static func usage(_ object: [String: Any]?) -> TokenUsage? {
        guard let object else { return nil }
        let input = (object["promptTokenCount"] as? NSNumber)?.intValue
        let output = (object["candidatesTokenCount"] as? NSNumber)?.intValue
        let thoughts = (object["thoughtsTokenCount"] as? NSNumber)?.intValue
        guard input != nil || output != nil || thoughts != nil else { return nil }
        let cached = (object["cachedContentTokenCount"] as? NSNumber)?.intValue
        return TokenUsage(input: input ?? 0, output: (output ?? 0) + (thoughts ?? 0), cachedInput: cached ?? 0)
    }
}
