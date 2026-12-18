// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import Foundation

/// Settings for one Gemini Live session (`BidiGenerateContent` over a WebSocket).
public struct GeminiLiveOptions: Hashable, Sendable {
    /// The model, from the live model setting. `gemini-live-1` is the
    /// production model in the documentation checked on 2026-12-18;
    /// `gemini-4-live` works the same way on this endpoint.
    public var model: String
    /// `thinkingLevel` (`minimal`, `low`, `medium`, `high`); nil leaves the
    /// model's fast default. At `low` and above only non-blocking tools are
    /// allowed, so the tools are declared non-blocking then.
    public var thinkingLevel: String?
    /// `MEDIA_RESOLUTION_LOW` keeps screen frames cheap.
    public var mediaResolution: String?
    /// Silence before the user's turn ends, in milliseconds; nil leaves the
    /// service default (about 800 ms).
    public var silenceDurationMs: Int?
    /// Words the speech recognizer should expect (app names, the user's
    /// common words); at most 100 are sent.
    public var vocabulary: [String]
    /// A prebuilt voice name; nil leaves the default voice.
    public var voice: String?
    /// Waits before reconnect attempts after a drop (1, 2 and 4 seconds:
    /// three attempts). A `goAway` rotation does not count as an attempt.
    public var reconnectDelays: [Double]
    /// Seconds to wait for `setupComplete`.
    public var setupTimeout: Double
    /// Microphone audio goes out in pieces of this many milliseconds.
    public var audioChunkMs: Int
    /// Resumption handles older than this (seconds since received) are not
    /// used: `gemini-live-1` forgets a session an hour after its client left.
    public var handleLifetime: Double

    public static let defaultModel = "gemini-live-1"

    public init(
        model: String = GeminiLiveOptions.defaultModel, thinkingLevel: String? = nil,
        mediaResolution: String? = "MEDIA_RESOLUTION_LOW", silenceDurationMs: Int? = 500, vocabulary: [String] = [],
        voice: String? = nil, reconnectDelays: [Double] = [1, 2, 4], setupTimeout: Double = 15, audioChunkMs: Int = 40,
        handleLifetime: Double = 3600
    ) {
        self.model = model
        self.thinkingLevel = thinkingLevel
        self.mediaResolution = mediaResolution
        self.silenceDurationMs = silenceDurationMs
        self.vocabulary = vocabulary
        self.voice = voice
        self.reconnectDelays = reconnectDelays
        self.setupTimeout = setupTimeout
        self.audioChunkMs = audioChunkMs
        self.handleLifetime = handleLifetime
    }

    /// True when tools must be declared non-blocking (thinking at `low` or above).
    var nonBlockingTools: Bool {
        guard let level = thinkingLevel?.lowercased() else { return false }
        return ["low", "medium", "high"].contains(level)
    }
}

/// Where the live socket goes and the setup message it starts with.
enum GeminiLiveSetup {
    /// Audio the API takes natively, and the audio it speaks.
    static let inputSampleRate = 16_000
    static let outputSampleRate = 24_000
    /// The API takes at most one video frame per second.
    static let maxFramesPerSecond = 1.0

    /// Everything a live session may carry: what the user says (as voice),
    /// screen frames, element names in tool results, and the instructions
    /// (which can hold the user's own context).
    static let carries: Set<ConsentCategory> = ConsentCategory.task.union([.voice])

    /// The live endpoint of a Gemini vendor entry: the same vendor and key,
    /// at `<origin>/ws` (the socket path is not below the REST base path),
    /// so the realtime consent is asked for separately from the REST one.
    /// The API version comes from the REST base (`/v1beta` → `v1beta`).
    static func endpoint(for vendor: VendorDescriptor) throws -> (vendor: VendorDescriptor, path: String) {
        guard let base = vendor.baseURL else { throw TransportRefusal.noAddress }
        let version = base.path.split(separator: "/").last.map(String.init).flatMap { $0.hasPrefix("v") ? $0 : nil }
            ?? "v1beta"
        let host = base.host.contains(":") ? "[\(base.host)]" : base.host
        let port = base.port.map { ":\($0)" } ?? ""
        var socketVendor = vendor
        do {
            socketVendor.baseURL = try ServiceAddress("\(base.scheme)://\(host)\(port)/ws")
        } catch {
            throw TransportRefusal.noAddress
        }
        return (socketVendor, "/google.ai.generativelanguage.\(version).GenerativeService.BidiGenerateContent")
    }

    /// The `setup` message. `handle` resumes an earlier session.
    static func message(
        options: GeminiLiveOptions, instructions: String, tools: [LiveToolSpec], handle: String?
    ) -> JSONValue {
        let model = options.model.hasPrefix("models/") ? options.model : "models/" + options.model
        var generation: [String: JSONValue] = ["responseModalities": .array([.string("AUDIO")])]
        if let resolution = options.mediaResolution { generation["mediaResolution"] = .string(resolution) }
        if let level = options.thinkingLevel { generation["thinkingConfig"] = .object(["thinkingLevel": .string(level)]) }
        if let voice = options.voice {
            generation["speechConfig"] = .object([
                "voiceConfig": .object(["prebuiltVoiceConfig": .object(["voiceName": .string(voice)])])
            ])
        }

        var setup: [String: JSONValue] = [
            "model": .string(model),
            "generationConfig": .object(generation),
            "outputAudioTranscription": .object([:]),
            "contextWindowCompression": .object(["slidingWindow": .object([:])]),
            "sessionResumption": .object(handle.map { ["handle": .string($0)] } ?? [:]),
        ]
        let words = options.vocabulary.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        setup["inputAudioTranscription"] = .object(
            words.isEmpty ? [:] : ["customVocabulary": .array(words.prefix(100).map(JSONValue.string))])
        if !instructions.isEmpty {
            setup["systemInstruction"] = .object(["parts": .array([.object(["text": .string(instructions)])])])
        }
        if !tools.isEmpty {
            let behavior = options.nonBlockingTools ? "NON_BLOCKING" : "BLOCKING"
            let declarations = tools.map { tool -> JSONValue in
                var d: [String: JSONValue] = [
                    "name": .string(tool.name), "description": .string(tool.description), "behavior": .string(behavior),
                ]
                if tool.parameters != .null, tool.parameters != .object([:]) { d["parameters"] = tool.parameters }
                return .object(d)
            }
            setup["tools"] = .array([.object(["functionDeclarations": .array(declarations)])])
        }
        var input: [String: JSONValue] = ["activityHandling": .string("START_OF_ACTIVITY_INTERRUPTS")]
        if let ms = options.silenceDurationMs {
            input["automaticActivityDetection"] = .object(["silenceDurationMs": .number(Double(ms))])
        }
        setup["realtimeInputConfig"] = .object(input)
        return .object(["setup": .object(setup)])
    }

    // MARK: client messages

    static func audio(_ pcm: Data, rate: Int) -> JSONValue {
        .object([
            "realtimeInput": .object([
                "audio": .object([
                    "mimeType": .string("audio/pcm;rate=\(rate)"), "data": .string(pcm.base64EncodedString()),
                ])
            ])
        ])
    }

    static let audioStreamEnd: JSONValue = .object(["realtimeInput": .object(["audioStreamEnd": .bool(true)])])

    static func video(_ jpeg: Data) -> JSONValue {
        .object([
            "realtimeInput": .object([
                "video": .object(["mimeType": .string("image/jpeg"), "data": .string(jpeg.base64EncodedString())])
            ])
        ])
    }

    static func text(_ text: String) -> JSONValue {
        .object(["realtimeInput": .object(["text": .string(text)])])
    }

    /// `id` nil for a call the service sent without one.
    static func toolResponse(id: String?, name: String, result: JSONValue) -> JSONValue {
        var response: [String: JSONValue] = ["name": .string(name), "response": result]
        if let id { response["id"] = .string(id) }
        return .object(["toolResponse": .object(["functionResponses": .array([.object(response)])])])
    }

    /// The text that tells the model a call it made before a reconnect has
    /// finished, when the resumed session no longer knows the call. Prompts
    /// to models stay English.
    static func lateResult(name: String, arguments: JSONValue, result: JSONValue) -> String {
        "[tool result after reconnecting] Your earlier \(name) call already ran; do not repeat it. "
            + "Arguments: \(encode(arguments)). Result: \(encode(result))"
    }

    // MARK: encoding

    static func encode(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else { return "null" }
        return String(decoding: data, as: UTF8.self)
    }
}
