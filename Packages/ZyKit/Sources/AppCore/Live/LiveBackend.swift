// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// What a realtime service accepts, so the session paces what it sends.
public struct LiveLimits: Hashable, Sendable {
    /// Most screen frames per second the service takes; faster frames are dropped.
    public var maxFramesPerSecond: Double
    /// Sample rate of the mono PCM16 little-endian audio `send(audio:)` expects.
    public var inputSampleRate: Int
    /// Sample rate of the mono PCM16 little-endian audio the model speaks.
    public var outputSampleRate: Int
    /// True when each image is a separate, costly item (send changed regions);
    /// false when frames form a video stream (send them whole).
    public var prefersCrops: Bool

    public init(maxFramesPerSecond: Double, inputSampleRate: Int, outputSampleRate: Int, prefersCrops: Bool) {
        self.maxFramesPerSecond = maxFramesPerSecond
        self.inputSampleRate = inputSampleRate
        self.outputSampleRate = outputSampleRate
        self.prefersCrops = prefersCrops
    }
}

/// A function the realtime model may call (`act`, `find`, `check`, `say`,
/// `draw`, `task`). `parameters` is a JSON Schema object.
public struct LiveToolSpec: Hashable, Sendable {
    public var name: String
    public var description: String
    public var parameters: JSONValue

    public init(name: String, description: String, parameters: JSONValue) {
        self.name = name
        self.description = description
        self.parameters = parameters
    }
}

/// One function call from the realtime model. `id` is the service's call id;
/// a backend hands each id to the session at most once, even when the
/// service delivers it again after a reconnect.
public struct LiveToolCall: Hashable, Sendable {
    public var id: String
    public var name: String
    /// The arguments object (empty object when the model sent none).
    public var arguments: JSONValue

    public init(id: String, name: String, arguments: JSONValue) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }
}

/// Tokens by kind, as the service reported them for one response.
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

    public var total: Int { inputText + inputAudio + inputImage + outputText + outputAudio }

    public mutating func add(_ other: LiveUsage) {
        inputText += other.inputText
        inputAudio += other.inputAudio
        inputImage += other.inputImage
        outputText += other.outputText
        outputAudio += other.outputAudio
    }
}

/// Something that happened in a realtime session.
public enum LiveEvent: Hashable, Sendable {
    /// The service heard the user start (true) or stop (false) speaking.
    case userSpeaking(Bool)
    /// More of what the user said, as text; `final` closes the utterance.
    case userTranscript(String, final: Bool)
    /// More of what the model says, as text.
    case modelTranscript(String)
    /// Model speech: mono PCM16 little-endian at `sampleRate`.
    case modelAudio(Data, sampleRate: Int)
    /// The user spoke over the model: stop playing its audio now and drop
    /// the reply in progress.
    case interrupted
    /// The model finished its turn.
    case turnComplete
    /// Run this tool and answer with `reply(to:_:)`.
    case toolCall(LiveToolCall)
    /// These calls should not have run: stop them if they are still running.
    case toolCallsCancelled([String])
    case usage(LiveUsage)
    /// Moving to a new connection: attempt 0 when the service asked for it
    /// (its connections have a time limit), 1, 2, ... after a drop. Do not
    /// act on the screen until `.reconnected`.
    case reconnecting(attempt: Int)
    /// Connected again; `resumed` is false when the service could not keep
    /// the conversation and a new one began.
    case reconnected(resumed: Bool)
}

/// One persistent realtime connection: microphone audio and screen frames
/// go in continuously; transcripts, speech and tool calls come out.
///
/// `events` ends normally after `close()`, and with the error when the
/// session failed for good (a refused key, no consent, reconnecting gave up).
public protocol LiveBackend: Sendable {
    var limits: LiveLimits { get }
    var events: AsyncThrowingStream<LiveEvent, any Error> { get }

    /// Opens the connection and waits until the service is ready.
    func connect(instructions: String, tools: [LiveToolSpec]) async throws
    /// Mono PCM16 little-endian microphone audio at `limits.inputSampleRate`,
    /// in pieces of any size.
    func send(audio: Data) async throws
    /// The microphone paused (more than about a second of no audio).
    func endAudio() async throws
    /// A masked screen frame. Frames faster than `limits.maxFramesPerSecond`
    /// are dropped.
    func send(frame: Frame, note: String?) async throws
    func send(text: String) async throws
    /// Answers `call` with `result` (a JSON object).
    func reply(to call: LiveToolCall, _ result: JSONValue) async throws
    /// Ends the session at once: stops reconnecting, closes the connection
    /// and ends `events`.
    func close() async
}
