// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import Foundation

/// Reads an OpenAI-compatible chat completions stream
/// (`chat.completion.chunk` events).
///
/// - `choices[0].delta.content`: a piece of the reply (a string, or a list
///   of `{"type":"text","text":…}` parts as some servers send).
/// - `data: [DONE]`: the protocol's end; only now is the reply whole. The
///   last usage seen is passed on just before it, so vendors that repeat
///   usage in every chunk (or put it inside the choice) count once.
/// - `finish_reason` `length`: cut short by the token cap (`.truncated`);
///   `content_filter` or `sensitive`: stopped by a filter (`.refused`);
///   `error`: the vendor failed mid-stream (`.overloaded` unless an error
///   object says more).
/// - an `error` member in any chunk: the vendor's error, classified by its
///   code; a numeric code is read as an HTTP status (OpenRouter).
/// - `delta.refusal`: the model refused (`.refused`); its words are not kept.
///
/// Reasoning text (`reasoning_content`, `reasoning`), tool calls and roles
/// carry nothing the planner needs and are skipped.
public struct ChatCompletionsEventDecoder: StreamEventDecoder {
    private var usage: TokenUsage?

    public init() {}

    public mutating func decode(_ event: ServerSentEvent) throws -> [StreamStep] {
        let data = event.data.trimmingCharacters(in: .whitespacesAndNewlines)
        if data.isEmpty { return [] }
        if data == "[DONE]" {
            if let usage { return [.usage(usage), .completed] }
            return [.completed]
        }
        guard let object = (try? JSONSerialization.jsonObject(with: Data(data.utf8))) as? [String: Any] else {
            throw ProviderError(.badReply, code: "event_not_json")
        }
        if let error = object["error"], !(error is NSNull) {
            throw Self.streamedError(object)
        }
        if let found = Self.usage(object["usage"] as? [String: Any]) { usage = found }
        guard let choices = object["choices"] as? [[String: Any]] else { return [] }
        // One choice is asked for; another index is never the reply.
        guard let choice = choices.first(where: { (($0["index"] as? NSNumber)?.intValue ?? 0) == 0 }) else { return [] }
        if let found = Self.usage(choice["usage"] as? [String: Any]) { usage = found }

        var steps: [StreamStep] = []
        if let delta = choice["delta"] as? [String: Any] {
            if let refusal = delta["refusal"] as? String, !refusal.isEmpty {
                // The refusal text is the model's words about the screen: not kept.
                throw ProviderError(.refused, code: "refusal")
            }
            if let text = Self.text(delta["content"]), !text.isEmpty { steps.append(.text(text)) }
        }
        if let reason = choice["finish_reason"] as? String {
            switch reason {
            case "length":
                throw ProviderError(.truncated, code: "length")
            case "content_filter", "sensitive":
                throw ProviderError(.refused, code: reason)
            case "error":
                throw ProviderError(.overloaded, code: "finish_error")
            default:
                // stop, tool_calls, eos and the like: the end follows as [DONE].
                break
            }
        }
        return steps
    }

    /// `content` as a string, or the text parts of a list of parts.
    static func text(_ content: Any?) -> String? {
        switch content {
        case let s as String:
            return s
        case let parts as [[String: Any]]:
            let texts = parts.compactMap { part -> String? in
                guard (part["type"] as? String ?? "text") == "text" else { return nil }
                return part["text"] as? String
            }
            return texts.isEmpty ? nil : texts.joined()
        default:
            return nil
        }
    }

    /// An `error` member inside the stream.
    static func streamedError(_ object: [String: Any]) -> ProviderError {
        let detail = ErrorDetail(object: object)
        var fallback = ProviderError.Kind.overloaded
        if let code = detail.code, let status = Int(code), (400..<600).contains(status) {
            fallback = ProviderError.kindFor(status: status, detail: detail)
        }
        if let named = codeKinds[(detail.code ?? "").lowercased()] { fallback = named }
        return ProviderError.streamed(object, fallback: fallback)
    }

    /// Codes some compatible vendors use that the shared table does not name.
    static let codeKinds: [String: ProviderError.Kind] = [
        "data_inspection_failed": .refused,
        "arrearage": .quotaExceeded,
        "insufficient_user_quota": .quotaExceeded,
    ]

    /// `prompt_tokens`, `completion_tokens` and the cached input count
    /// (`prompt_tokens_details.cached_tokens`, or DeepSeek's
    /// `prompt_cache_hit_tokens`).
    static func usage(_ object: [String: Any]?) -> TokenUsage? {
        guard let object else { return nil }
        let input = (object["prompt_tokens"] as? NSNumber)?.intValue
        let output = (object["completion_tokens"] as? NSNumber)?.intValue
        guard input != nil || output != nil else { return nil }
        let details = object["prompt_tokens_details"] as? [String: Any]
        let cached = (details?["cached_tokens"] as? NSNumber)?.intValue
            ?? (object["prompt_cache_hit_tokens"] as? NSNumber)?.intValue
        return TokenUsage(input: input ?? 0, output: output ?? 0, cachedInput: cached ?? 0)
    }
}
