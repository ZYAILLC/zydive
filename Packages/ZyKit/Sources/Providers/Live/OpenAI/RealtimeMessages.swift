// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import Foundation

/// The client events of the OpenAI Realtime API (GA interface, WebSocket),
/// as the JSON text sent on the socket. Pure, so the shapes are tested
/// against recorded samples.
enum RealtimeClientEvent {
    /// `session.update` for a realtime (speech-to-speech) session: server
    /// voice activity detection that answers and lets the user cut in,
    /// 24 kHz PCM16 both ways, transcription of what the user says, and
    /// the tools.
    static func sessionUpdate(instructions: String, tools: [ToolSpec], options: OpenAIRealtimeOptions) -> String {
        if options.dialect == .qwen { return qwenSessionUpdate(instructions: instructions, tools: tools, options: options) }
        var input: [String: JSONValue] = [
            "format": pcmFormat,
            "turn_detection": .object([
                "type": .string("server_vad"),
                "threshold": .number(options.speechThreshold),
                "silence_duration_ms": .number(Double(options.silenceMilliseconds)),
                "create_response": .bool(true),
                "interrupt_response": .bool(true),
            ]),
        ]
        if let model = options.transcriptionModel {
            input["transcription"] = .object(["model": .string(model)])
        }
        if let kind = options.noiseReduction {
            input["noise_reduction"] = .object(["type": .string(kind)])
        }
        var audio: [String: JSONValue] = ["input": .object(input)]
        if options.speak {
            audio["output"] = .object(["format": pcmFormat, "voice": .string(options.voice)])
        }
        let session: [String: JSONValue] = [
            "type": .string("realtime"),
            "instructions": .string(instructions),
            "output_modalities": .array([.string(options.speak ? "audio" : "text")]),
            "audio": .object(audio),
            "tools": .array(
                tools.map { t in
                    .object([
                        "type": .string("function"), "name": .string(t.name), "description": .string(t.description),
                        "parameters": t.parameters,
                    ])
                }),
            "tool_choice": .string("auto"),
        ]
        return encode(["type": .string("session.update"), "session": .object(session)])
    }

    /// Qwen's `session.update`: text or text and voice out, PCM at 16 kHz
    /// in and 24 kHz out, its own transcription model, server voice
    /// activity detection and the tools under `function`.
    static func qwenSessionUpdate(instructions: String, tools: [ToolSpec], options: OpenAIRealtimeOptions) -> String {
        var audio: [String: JSONValue] = [
            "input": .object(["format": .object(["type": .string("pcm"), "sample_rate": .number(16_000)])])
        ]
        if options.speak {
            audio["output"] = .object([
                "voice": .string(options.voice),
                "format": .object(["type": .string("pcm"), "sample_rate": .number(24_000)]),
            ])
        }
        var session: [String: JSONValue] = [
            "modalities": .array(options.speak ? [.string("text"), .string("audio")] : [.string("text")]),
            "instructions": .string(instructions),
            "audio": .object(audio),
            "turn_detection": .object([
                "type": .string("server_vad"),
                "threshold": .number(options.speechThreshold),
                // The service takes 200 to 6000 ms.
                "silence_duration_ms": .number(Double(min(6000, max(200, options.silenceMilliseconds)))),
            ]),
            "tools": .array(
                tools.map { t in
                    .object([
                        "type": .string("function"),
                        "function": .object([
                            "name": .string(t.name), "description": .string(t.description), "parameters": t.parameters,
                        ]),
                    ])
                }),
        ]
        if let model = options.transcriptionModel {
            session["input_audio_transcription"] = .object(["model": .string(model)])
        }
        // Frames stay in the context (nothing deletes them): the compact
        // form costs a quarter of the tokens.
        session["video"] = .object(["input": .object(["representation_compact": .string("normal")])])
        return encode(["type": .string("session.update"), "session": .object(session)])
    }

    /// Largest JPEG Qwen's image buffer takes, before base64 (256 KB after).
    static let qwenImageBytes = 190_000

    /// A screen frame for Qwen's image buffer (JPEG as base64).
    static func bufferedImage(_ jpeg: Data) -> String {
        encode(["type": .string("input_image_buffer.append"), "image": .string(jpeg.base64EncodedString())])
    }

    static let pcmFormat: JSONValue = .object(["type": .string("audio/pcm"), "rate": .number(24_000)])

    /// A piece of microphone audio (PCM16 mono, 24 kHz).
    static func appendAudio(_ pcm: Data) -> String {
        encode(["type": .string("input_audio_buffer.append"), "audio": .string(pcm.base64EncodedString())])
    }

    /// A screen frame as a user message with one JPEG image (and a note before it).
    static func image(itemID: String, jpeg: Data, note: String?) -> String {
        var content: [JSONValue] = []
        if let note, !note.isEmpty {
            content.append(.object(["type": .string("input_text"), "text": .string(note)]))
        }
        content.append(
            .object([
                "type": .string("input_image"),
                "image_url": .string("data:image/jpeg;base64," + jpeg.base64EncodedString()),
            ]))
        return createItem(
            .object([
                "id": .string(itemID), "type": .string("message"), "role": .string("user"), "content": .array(content),
            ]))
    }

    /// A message the user typed (or a note from the app on their behalf).
    static func userText(_ text: String) -> String {
        createItem(message(role: "user", text: text))
    }

    /// The model's own earlier words, put back after a reconnect.
    static func assistantText(_ text: String) -> String {
        createItem(message(role: "assistant", text: text))
    }

    /// An earlier function call, put back after a reconnect so its output
    /// (sent now or later) belongs to a call the new session knows.
    static func functionCall(_ call: ToolCall) -> String {
        createItem(
            .object([
                "type": .string("function_call"), "call_id": .string(call.id), "name": .string(call.name),
                "arguments": .string(encode(call.arguments)),
            ]))
    }

    /// The result of a function call; the output is the result as JSON text.
    static func functionOutput(callID: String, _ result: JSONValue) -> String {
        createItem(
            .object([
                "type": .string("function_call_output"), "call_id": .string(callID), "output": .string(encode(result)),
            ]))
    }

    static func deleteItem(_ itemID: String) -> String {
        encode(["type": .string("conversation.item.delete"), "item_id": .string(itemID)])
    }

    static let createResponse = encode(["type": .string("response.create")])
    static let cancelResponse = encode(["type": .string("response.cancel")])

    private static func message(role: String, text: String) -> JSONValue {
        .object([
            "type": .string("message"), "role": .string(role),
            "content": .array([
                .object(["type": .string(role == "assistant" ? "output_text" : "input_text"), "text": .string(text)])
            ]),
        ])
    }

    private static func createItem(_ item: JSONValue) -> String {
        encode(["type": .string("conversation.item.create"), "item": item])
    }

    static func encode(_ object: [String: JSONValue]) -> String {
        encode(.object(object))
    }

    /// Sorted keys, slashes not escaped. A `JSONValue` always encodes.
    static func encode(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// A server event of the OpenAI Realtime API, reduced to what the session uses.
enum RealtimeServerEvent: Hashable, Sendable {
    case sessionCreated
    case sessionUpdated
    case responseCreated(id: String)
    /// A piece of the model's voice (PCM16, 24 kHz).
    case audioDelta(responseID: String, Data)
    /// A piece of the reply text, or of the transcript of the model's voice.
    case textDelta(responseID: String, String)
    case userTranscriptDelta(String)
    case userTranscriptDone(String)
    case speechStarted
    case speechStopped
    /// A function call whose arguments are complete (an interrupted call
    /// never arrives as one).
    case functionCall(ToolCall)
    /// `status`: completed, cancelled, failed, incomplete.
    case responseDone(id: String, status: String, usage: LiveUsage?)
    case error(ProviderError)
    /// Anything else (rate limits, item bookkeeping): ignored.
    case other(String)
    /// Not JSON, or not an object with a type.
    case unreadable

    init(json text: String) {
        guard let data = text.data(using: .utf8),
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let type = object["type"] as? String
        else {
            self = .unreadable
            return
        }
        self = Self.read(type, object)
    }

    private static func read(_ type: String, _ e: [String: Any]) -> RealtimeServerEvent {
        switch type {
        case "session.created":
            return .sessionCreated
        case "session.updated":
            return .sessionUpdated
        case "response.created":
            return .responseCreated(id: string((e["response"] as? [String: Any])?["id"]))
        case "response.output_audio.delta", "response.audio.delta":
            guard let delta = Data(base64Encoded: string(e["delta"])) else { return .unreadable }
            return .audioDelta(responseID: string(e["response_id"]), delta)
        case "response.output_text.delta", "response.output_audio_transcript.delta", "response.text.delta",
            "response.audio_transcript.delta":
            return .textDelta(responseID: string(e["response_id"]), string(e["delta"]))
        case "conversation.item.input_audio_transcription.delta":
            // Qwen sends the settled text and the part still changing.
            if e["delta"] == nil { return .userTranscriptDelta(string(e["text"]) + string(e["stash"])) }
            return .userTranscriptDelta(string(e["delta"]))
        case "conversation.item.input_audio_transcription.completed":
            return .userTranscriptDone(string(e["transcript"]))
        case "input_audio_buffer.speech_started":
            return .speechStarted
        case "input_audio_buffer.speech_stopped":
            return .speechStopped
        case "response.output_item.done":
            // The arguments stream can end even when the call was cut
            // short; only a completed function call item counts.
            guard let item = e["item"] as? [String: Any], item["type"] as? String == "function_call",
                item["status"] as? String == "completed"
            else { return .other(type) }
            let id = string(item["call_id"])
            guard !id.isEmpty else { return .unreadable }
            return .functionCall(ToolCall(id: id, name: string(item["name"]), arguments: arguments(string(item["arguments"]))))
        case "response.done":
            let response = e["response"] as? [String: Any] ?? [:]
            return .responseDone(
                id: string(response["id"]), status: string(response["status"]),
                usage: (response["usage"] as? [String: Any]).map(usage))
        case "error":
            return .error(ProviderError.streamed(e))
        default:
            return .other(type)
        }
    }

    /// The arguments text as a JSON object; anything else as `{"_raw": text}`.
    static func arguments(_ text: String) -> JSONValue {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .object([:]) }
        if let data = trimmed.data(using: .utf8), let value = try? JSONDecoder().decode(JSONValue.self, from: data),
            case .object = value
        {
            return value
        }
        return .object(["_raw": .string(text)])
    }

    /// Token counts by kind; plain totals when the details are missing.
    static func usage(_ u: [String: Any]) -> LiveUsage {
        // OpenAI: `input_token_details`; Qwen: `input_tokens_details`.
        let input = (u["input_token_details"] ?? u["input_tokens_details"]) as? [String: Any]
        let output = (u["output_token_details"] ?? u["output_tokens_details"]) as? [String: Any]
        var out = LiveUsage(
            inputText: int(input?["text_tokens"]), inputAudio: int(input?["audio_tokens"]),
            inputImage: int(input?["image_tokens"]), outputText: int(output?["text_tokens"]),
            outputAudio: int(output?["audio_tokens"]))
        if input == nil { out.inputText = int(u["input_tokens"]) }
        if output == nil { out.outputText = int(u["output_tokens"]) }
        return out
    }

    private static func string(_ value: Any?) -> String { value as? String ?? "" }

    private static func int(_ value: Any?) -> Int { (value as? NSNumber)?.intValue ?? 0 }
}
