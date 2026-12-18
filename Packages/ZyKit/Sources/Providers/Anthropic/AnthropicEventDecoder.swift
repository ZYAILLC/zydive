// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import Foundation

/// Reads the Anthropic Messages event stream.
///
/// - `message_start`: the input side of the usage (plain, cache writes,
///   cache reads).
/// - `content_block_delta` with a `text_delta`: a piece of the reply. Other
///   deltas (thinking, signatures) and other blocks (thinking, a refusal
///   fallback's marker) carry nothing the planner needs.
/// - `message_delta`: the stop reason and the output side of the usage.
///   `refusal` fails with `.refused`; `max_tokens` and
///   `model_context_window_exceeded` with `.truncated`.
/// - `message_stop`: the reply is whole; the usage is passed on first.
/// - `error`: the vendor's error, classified by its type (`overloaded_error`,
///   `rate_limit_error`, ...).
///
/// `ping` and unknown events are skipped.
public struct AnthropicEventDecoder: StreamEventDecoder {
    private var input: Int?
    private var cacheWrite = 0
    private var cacheRead = 0
    private var output: Int?

    public init() {}

    /// Stop reasons that mean the reply was cut short.
    static let truncatingStops: Set<String> = ["max_tokens", "model_context_window_exceeded", "pause_turn"]

    public mutating func decode(_ event: ServerSentEvent) throws -> [StreamStep] {
        let data = event.data.trimmingCharacters(in: .whitespaces)
        if data.isEmpty { return [] }
        guard let object = (try? JSONSerialization.jsonObject(with: Data(data.utf8))) as? [String: Any] else {
            throw ProviderError(.badReply, code: "event_not_json")
        }
        let type = object["type"] as? String ?? event.event ?? ""
        switch type {
        case "content_block_delta":
            guard let delta = object["delta"] as? [String: Any] else {
                throw ProviderError(.badReply, code: "delta_missing")
            }
            guard delta["type"] as? String == "text_delta" else { return [] }
            guard let text = delta["text"] as? String else { throw ProviderError(.badReply, code: "delta_missing") }
            return [.text(text)]
        case "message_start":
            let message = object["message"] as? [String: Any]
            take(message?["usage"] as? [String: Any])
            return []
        case "message_delta":
            take(object["usage"] as? [String: Any])
            let stop = (object["delta"] as? [String: Any])?["stop_reason"] as? String
            if stop == "refusal" {
                // What the model wrote before declining is not kept or shown.
                throw ProviderError(.refused, code: "refusal")
            }
            if let stop, Self.truncatingStops.contains(stop) { throw ProviderError(.truncated, code: stop) }
            return []
        case "message_stop":
            if let usage { return [.usage(usage), .completed] }
            return [.completed]
        case "error":
            throw ProviderError.streamed(object, fallback: .overloaded)
        default:
            return []
        }
    }

    /// The usage so far. `input` counts every input token, cached or not,
    /// as the other protocols do; `cachedInput` the ones read from the cache.
    var usage: TokenUsage? {
        guard input != nil || output != nil else { return nil }
        return TokenUsage(input: (input ?? 0) + cacheWrite + cacheRead, output: output ?? 0, cachedInput: cacheRead)
    }

    /// Takes the counts in `object`. Later events repeat the totals so far,
    /// so a later count replaces an earlier one.
    private mutating func take(_ object: [String: Any]?) {
        guard let object else { return }
        if let n = Self.count(object["input_tokens"]) { input = n }
        if let n = Self.count(object["cache_creation_input_tokens"]) { cacheWrite = n }
        if let n = Self.count(object["cache_read_input_tokens"]) { cacheRead = n }
        if let n = Self.count(object["output_tokens"]) { output = n }
    }

    private static func count(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let n = number.intValue
        return n >= 0 ? n : nil
    }
}
