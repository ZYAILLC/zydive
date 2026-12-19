// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// One persistent realtime session with a model that hears the user, sees
/// the screen and calls tools: microphone audio and screen frames go in
/// continuously, events come out (transcripts, the model's voice, tool
/// calls, barge-in, usage).
///
/// A backend only talks to its vendor. It never runs a tool itself: tool
/// calls come out as `LiveEvent.toolCall`, whoever owns the session runs
/// them through the command runner, and hands the result back with
/// `reply(to:_:)`. A backend delivers each call id at most once, also
/// across reconnects, so a call is never run twice.
public protocol LiveBackend: Sendable {
    /// What the vendor accepts.
    var limits: LiveLimits { get }

    /// Opens the session. Throws when the user has not agreed to send
    /// voice and screen to this vendor, when no key is saved, or when the
    /// vendor refuses the connection.
    func connect(instructions: String, tools: [ToolSpec]) async throws

    /// Mono signed 16-bit little-endian PCM at `limits.audioSampleRate`.
    func send(audio: Data) async throws

    /// The microphone paused (about a second or more of no audio), so a
    /// vendor that buffers audio can flush it. Vendors that detect pauses
    /// themselves ignore it.
    func endAudio() async throws

    /// A screen frame (already masked), with an optional short note sent
    /// with it. Frames faster than `limits.maxFramesPerSecond` are dropped.
    func send(frame: Frame, note: String?) async throws

    /// The frame taken right after the model's steps, sent with the note
    /// before the steps' result so the model sees what they did. Not held
    /// back by `limits.maxFramesPerSecond` where the vendor allows it.
    func sendAfterSteps(frame: Frame, note: String) async throws

    /// Text from the user (typed, or a note from the app), answered by the model.
    func send(text: String) async throws

    /// The result of a tool call. A second reply to the same call is ignored.
    func reply(to call: ToolCall, _ result: JSONValue) async throws

    /// Everything the session produces. Finishes after `close()`, and
    /// throws when the session ended on its own (the vendor closed it and
    /// it could not be resumed).
    var events: AsyncThrowingStream<LiveEvent, any Error> { get }

    /// Ends the session at once: no further events, no reconnect.
    func close() async
}

extension LiveBackend {
    public func endAudio() async throws {}

    public func sendAfterSteps(frame: Frame, note: String) async throws {
        try await send(frame: frame, note: note)
    }
}

/// What a realtime vendor accepts.
public struct LiveLimits: Hashable, Sendable {
    /// Most screen frames per second worth sending.
    public var maxFramesPerSecond: Double
    /// The PCM16 sample rate the vendor wants for microphone audio.
    public var audioSampleRate: Int
    /// The PCM16 sample rate of the model's own voice (`LiveEvent.audio`);
    /// the same as `audioSampleRate` unless the vendor says otherwise.
    public var outputSampleRate: Int
    /// True when every image is a separate, costly item in the context, so
    /// sending only the changed region is better than the whole screen.
    public var prefersCrops: Bool

    public init(maxFramesPerSecond: Double, audioSampleRate: Int, outputSampleRate: Int? = nil, prefersCrops: Bool) {
        self.maxFramesPerSecond = maxFramesPerSecond
        self.audioSampleRate = audioSampleRate
        self.outputSampleRate = outputSampleRate ?? audioSampleRate
        self.prefersCrops = prefersCrops
    }
}

/// A function the realtime model may call.
public struct ToolSpec: Hashable, Sendable {
    public var name: String
    /// English; models read it.
    public var description: String
    /// JSON Schema of the arguments (an object schema).
    public var parameters: JSONValue

    public init(name: String, description: String, parameters: JSONValue) {
        self.name = name
        self.description = description
        self.parameters = parameters
    }
}

/// A function call from the realtime model. `id` is the vendor's call id:
/// the key that keeps one call from running twice.
public struct ToolCall: Hashable, Sendable, CustomStringConvertible {
    public var id: String
    public var name: String
    /// The arguments object. Arguments that were not valid JSON arrive as
    /// `{"_raw": "<text>"}` so the runner can answer with an error.
    public var arguments: JSONValue

    public init(id: String, name: String, arguments: JSONValue) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }

    /// Without the arguments (they can hold what the user said or typed).
    public var description: String { "ToolCall(\(name))" }
}

/// Token counts of a realtime session by kind.
public struct LiveUsage: Hashable, Sendable {
    public var inputText = 0
    public var inputAudio = 0
    public var inputImage = 0
    public var outputText = 0
    public var outputAudio = 0

    public init(inputText: Int = 0, inputAudio: Int = 0, inputImage: Int = 0, outputText: Int = 0, outputAudio: Int = 0) {
        self.inputText = inputText
        self.inputAudio = inputAudio
        self.inputImage = inputImage
        self.outputText = outputText
        self.outputAudio = outputAudio
    }

    public static func + (a: LiveUsage, b: LiveUsage) -> LiveUsage {
        LiveUsage(
            inputText: a.inputText + b.inputText, inputAudio: a.inputAudio + b.inputAudio,
            inputImage: a.inputImage + b.inputImage, outputText: a.outputText + b.outputText,
            outputAudio: a.outputAudio + b.outputAudio)
    }

    public var total: Int { inputText + inputAudio + inputImage + outputText + outputAudio }
}

/// One thing that happened in a realtime session.
public enum LiveEvent: Hashable, Sendable {
    /// What the user said, as recognised by the vendor: pieces while they
    /// speak (`final` false), then the whole utterance (`final` true).
    case userTranscript(String, final: Bool)
    /// A piece of the model's reply as text (or the transcript of its voice).
    case modelTranscript(String)
    /// A piece of the model's voice: PCM16 mono at `LiveLimits.outputSampleRate`.
    case audio(Data)
    /// The model asks for a tool to run. Delivered once per call id.
    case toolCall(ToolCall)
    /// The vendor withdrew calls that are still running (by call id).
    case toolCallsCancelled([String])
    /// The user started (true) or stopped (false) speaking. On true, stop
    /// playing the model's voice at once.
    case userSpeaking(Bool)
    /// The model's reply was cut short (the user spoke over it, or it was cancelled).
    case interrupted
    /// The model finished its turn.
    case turnComplete
    /// Tokens used by the turn that just finished.
    case usage(LiveUsage)
    /// The connection dropped; trying again (`attempt` from 1). Attempt 0
    /// means the vendor itself asked to move to a new connection (its
    /// connections have a time limit). Run no actions until `.resumed`.
    case reconnecting(attempt: Int)
    /// The connection is back after a drop. When the vendor could not keep
    /// the conversation and a new one began, `.warning(code:
    /// "session_restarted")` comes just before.
    case resumed
    /// The vendor reported a problem that did not end the session (a code only).
    case warning(code: String)
}
