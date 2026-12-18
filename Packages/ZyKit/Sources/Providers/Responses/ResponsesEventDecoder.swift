// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import Foundation

/// Reads the OpenAI Responses event stream.
///
/// - `response.output_text.delta`: a piece of the reply.
/// - `response.completed`: the reply is whole; its usage is passed on.
/// - `response.failed`, `error`: the vendor's error, classified by its code.
/// - `response.incomplete`: cut short (`.truncated`), or `.refused` when a
///   content filter stopped it.
/// - `response.refusal.done`: the model refused (`.refused`).
///
/// Everything else (created, in-progress, output items, reasoning) carries
/// nothing the planner needs and is skipped.
public struct ResponsesEventDecoder: StreamEventDecoder {
    public init() {}

    public mutating func decode(_ event: ServerSentEvent) throws -> [StreamStep] {
        let data = event.data.trimmingCharacters(in: .whitespaces)
        if data.isEmpty || data == "[DONE]" { return [] }
        guard let object = (try? JSONSerialization.jsonObject(with: Data(data.utf8))) as? [String: Any] else {
            throw ProviderError(.badReply, code: "event_not_json")
        }
        let type = object["type"] as? String ?? event.event ?? ""
        switch type {
        case "response.output_text.delta":
            guard let delta = object["delta"] as? String else { throw ProviderError(.badReply, code: "delta_missing") }
            return [.text(delta)]
        case "response.completed":
            let response = object["response"] as? [String: Any]
            if let usage = Self.usage(response?["usage"] as? [String: Any]) { return [.usage(usage), .completed] }
            return [.completed]
        case "response.failed":
            throw ProviderError.streamed(object, fallback: .overloaded)
        case "error":
            throw ProviderError.streamed(object, fallback: .badReply)
        case "response.incomplete":
            let response = object["response"] as? [String: Any]
            let reason = (response?["incomplete_details"] as? [String: Any])?["reason"] as? String
            throw ProviderError(reason == "content_filter" ? .refused : .truncated, code: reason ?? "incomplete")
        case "response.refusal.done":
            // The refusal text is the model's words about the screen: not kept.
            throw ProviderError(.refused, code: "refusal")
        default:
            return []
        }
    }

    /// `input_tokens`, `output_tokens`, `input_tokens_details.cached_tokens`.
    static func usage(_ object: [String: Any]?) -> TokenUsage? {
        guard let object else { return nil }
        let input = (object["input_tokens"] as? NSNumber)?.intValue
        let output = (object["output_tokens"] as? NSNumber)?.intValue
        guard input != nil || output != nil else { return nil }
        let cached = ((object["input_tokens_details"] as? [String: Any])?["cached_tokens"] as? NSNumber)?.intValue
        return TokenUsage(input: input ?? 0, output: output ?? 0, cachedInput: cached ?? 0)
    }
}
