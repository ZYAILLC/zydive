import AppCore
import Foundation
import Synchronization

/// A realtime vendor played from a script, for running live conversations
/// without any network: `LiveConversationRun` makes it emit what a vendor
/// would (the user's transcripts, the model's voice and words, tool calls,
/// barge-in, withdrawn calls), and it records what the app sent back
/// (microphone audio, frames, tool results). Nothing leaves the process.
public final class ScriptedLiveModel: LiveBackend {
    struct State {
        var connected = false
        var closed = false
        var audioPieces = 0
        var frames: [UInt32] = []
        var texts: [String] = []
        var replies: [String: JSONValue] = [:]
        var waiting: [String: [CheckedContinuation<JSONValue?, Never>]] = [:]
        var instructions = ""
        var tools: [String] = []
    }

    public let limits: LiveLimits
    public let events: AsyncThrowingStream<LiveEvent, any Error>
    private let sink: AsyncThrowingStream<LiveEvent, any Error>.Continuation
    private let state = Mutex(State())

    public init(limits: LiveLimits = LiveLimits(maxFramesPerSecond: 2, audioSampleRate: 24_000, prefersCrops: false)) {
        self.limits = limits
        (events, sink) = AsyncThrowingStream.makeStream(bufferingPolicy: .unbounded)
    }

    // MARK: LiveBackend

    public func connect(instructions: String, tools: [ToolSpec]) async throws {
        state.withLock { s in
            s.connected = true
            s.instructions = instructions
            s.tools = tools.map(\.name)
        }
    }

    public func send(audio: Data) async throws { state.withLock { $0.audioPieces += 1 } }
    public func send(frame: Frame, note: String?) async throws { state.withLock { $0.frames.append(frame.seq) } }
    public func send(text: String) async throws { state.withLock { $0.texts.append(text) } }

    public func reply(to call: ToolCall, _ result: JSONValue) async throws {
        let waiters = state.withLock { s -> [CheckedContinuation<JSONValue?, Never>] in
            // A second reply to the same call is ignored, as the vendors do.
            guard s.replies[call.id] == nil else { return [] }
            s.replies[call.id] = result
            return s.waiting.removeValue(forKey: call.id) ?? []
        }
        for w in waiters { w.resume(returning: result) }
    }

    public func close() async {
        let waiters = state.withLock { s -> [CheckedContinuation<JSONValue?, Never>] in
            s.closed = true
            defer { s.waiting = [:] }
            return s.waiting.values.flatMap { $0 }
        }
        for w in waiters { w.resume(returning: nil) }
        sink.finish()
    }

    // MARK: the vendor's side

    /// Sends `event` to the app as the vendor would.
    public func emit(_ event: LiveEvent) { sink.yield(event) }

    /// The result of call `id`, once the app replied; nil when the session
    /// closed first.
    public func result(of id: String) async -> JSONValue? {
        await withCheckedContinuation { c in
            let ready: JSONValue?? = state.withLock { s in
                if let r = s.replies[id] { return .some(r) }
                if s.closed { return .some(nil) }
                s.waiting[id, default: []].append(c)
                return nil
            }
            if let ready { c.resume(returning: ready) }
        }
    }

    // MARK: what was sent

    public var connected: Bool { state.withLock { $0.connected } }
    public var closed: Bool { state.withLock { $0.closed } }
    /// Microphone pieces the app sent.
    public var audioPieces: Int { state.withLock { $0.audioPieces } }
    /// Sequence numbers of the frames the app sent.
    public var frames: [UInt32] { state.withLock { $0.frames } }
    /// Notes the app sent as text (a delegated task ended, ...).
    public var texts: [String] { state.withLock { $0.texts } }
    /// Tool results by call id.
    public var replies: [String: JSONValue] { state.withLock { $0.replies } }
    /// The tools the app declared when connecting.
    public var tools: [String] { state.withLock { $0.tools } }
}

/// The microphone and speaker of a live conversation without any audio
/// device: `talk` stands for the user speaking into the microphone (silent
/// PCM, never a recording), the model's voice is counted, not played.
public final class FakeLiveAudio: LiveAudioPort {
    struct State {
        var onAudio: (@Sendable (Data) -> Void)?
        var open = false
        var played = 0
        var queued = 0
        var interrupts = 0
        var cutWhilePlaying = 0
        var starts = 0
    }

    private let state = Mutex(State())

    public init() {}

    public func start(inputRate: Int, outputRate: Int, onAudio: @escaping @Sendable (Data) -> Void) throws {
        state.withLock { s in
            s.onAudio = onAudio
            s.open = true
            s.starts += 1
        }
    }

    public func play(_ pcm: Data) {
        state.withLock { s in
            s.played += 1
            s.queued += 1
        }
    }

    public func interrupt() {
        state.withLock { s in
            s.interrupts += 1
            if s.queued > 0 { s.cutWhilePlaying += 1 }
            s.queued = 0
        }
    }

    public func stop() {
        state.withLock { s in
            s.open = false
            s.onAudio = nil
            s.queued = 0
        }
    }

    public var microphoneOpen: Bool { state.withLock { $0.open } }

    /// The user speaks for `pieces` pieces of 40 ms of silence at 24 kHz.
    public func talk(pieces: Int = 3) {
        let deliver = state.withLock { $0.onAudio }
        for _ in 0..<pieces { deliver?(Data(count: 1_920)) }
    }

    /// Pieces of the model's voice handed to the speaker.
    public var played: Int { state.withLock { $0.played } }
    /// Times the voice was cut while some of it was still queued.
    public var cutWhilePlaying: Int { state.withLock { $0.cutWhilePlaying } }
    public var starts: Int { state.withLock { $0.starts } }
}
