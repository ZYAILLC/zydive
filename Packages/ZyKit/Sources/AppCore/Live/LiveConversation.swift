// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// One realtime conversation: the backend's events in, tool calls run on
/// the `LiveToolbox`, their results back to the backend; everything the
/// interface needs out as `updates`.
///
/// - A call id runs once. A call delivered again (after a reconnect) is not
///   run a second time, whether it is still running or already answered.
/// - Calls the vendor withdraws are cancelled and get no answer.
/// - While the connection is being restored nothing runs: the toolbox
///   refuses new lines and a batch in progress stops before its next line.
/// - The stop switch ends the conversation (its last stage) and the
///   toolbox refuses every action from the moment it trips.
/// - When a delegated task ends, the model gets a note.
public actor LiveConversation {
    /// What the interface hears.
    public enum Update: Sendable {
        /// Steps, confirmations, messages and drawings of the tools.
        case engine(EngineEvent)
        case userSaid(String, final: Bool)
        /// A piece of the model's reply (text or the transcript of its voice).
        case modelSaid(String)
        /// A piece of the model's voice.
        case modelAudio(Data)
        /// The user started speaking (stop playing the model's voice) or stopped.
        case userSpeaking(Bool)
        case interrupted
        case turnComplete
        case usage(LiveUsage)
        case reconnecting(attempt: Int)
        case resumed
        case warning(String)
        case ended(End)
    }

    public enum End: Hashable, Sendable {
        /// `close()` or the stop switch.
        case closed
        /// The vendor ended it and it could not be resumed (the error's type name only).
        case failed(String)
    }

    let backend: any LiveBackend
    public let toolbox: LiveToolbox
    public nonisolated let updates: AsyncStream<Update>
    private let sink: AsyncStream<Update>.Continuation

    private var running: [String: Task<Void, Never>] = [:]
    /// Calls that were answered (or withdrawn), newest last; at most 256.
    private var answered: [String] = []
    private var answeredSet = Set<String>()
    private var withdrawn = Set<String>()
    /// Calls delivered again and not run.
    public private(set) var repeatedCalls = 0
    private var pumps: [Task<Void, Never>] = []
    private var closed = false
    private var stopToken: StopSwitch.Token?

    /// `toolbox` is used by this conversation only: when it ends, the
    /// toolbox's event and note streams end too.
    let spoken: Bool

    /// - Parameter spoken: the model's replies are played as its voice;
    ///   false when they are only shown as text.
    public init(backend: any LiveBackend, toolbox: LiveToolbox, spoken: Bool = true) {
        self.backend = backend
        self.toolbox = toolbox
        self.spoken = spoken
        (updates, sink) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
    }

    /// Connects with the realtime instructions and tools and starts
    /// listening. Throws what the backend's `connect` throws (no consent,
    /// no key, refused).
    public func start() async throws {
        guard !closed else { return }
        try await backend.connect(instructions: LiveTools.instructions(spoken: spoken), tools: LiveTools.specs)
        // Closed while connecting (the stop switch, End): nothing starts, and
        // the backend that just connected is closed again.
        guard !closed else {
            await backend.close()
            return
        }
        let events = backend.events
        let toolEvents = toolbox.events
        let notes = toolbox.notes
        let sink = self.sink
        let backend = self.backend
        pumps = [
            Task { [weak self] in
                do {
                    for try await e in events {
                        guard let self else { return }
                        await self.on(e)
                    }
                    await self?.end(.closed)
                } catch {
                    await self?.end(.failed(String(describing: type(of: error))))
                }
            },
            Task {
                for await e in toolEvents { sink.yield(.engine(e)) }
            },
            Task {
                for await note in notes { try? await backend.send(text: note) }
            },
        ]
    }

    /// True once the conversation ended (`close()`, the stop switch, the vendor).
    public var isClosed: Bool { closed }

    /// Lets the process-wide stop end the conversation in its last stage
    /// (after keys were released, requests and confirmations cancelled).
    /// Attach it before `start()`, so a stop while connecting ends it too.
    public func attachStopSwitch() {
        guard stopToken == nil, let s = toolbox.wiring.stopSwitch else { return }
        stopToken = s.register(.stopAgents) { [weak self] in await self?.close() }
    }

    /// Ends the conversation at once: running calls are cancelled, the
    /// backend closes, `updates` ends.
    public func close() async {
        guard !closed else { return }
        await end(.closed)
        await backend.close()
    }

    private func end(_ how: End) async {
        guard !closed else { return }
        closed = true
        for (_, t) in running { t.cancel() }
        running = [:]
        for p in pumps { p.cancel() }
        if let stopToken { toolbox.wiring.stopSwitch?.remove(stopToken) }
        await toolbox.setConnected(false)
        await toolbox.finish()
        sink.yield(.ended(how))
        sink.finish()
    }

    // MARK: events

    func on(_ event: LiveEvent) async {
        guard !closed else { return }
        switch event {
        case .toolCall(let call):
            take(call)
        case .toolCallsCancelled(let ids):
            for id in ids {
                guard let t = running[id] else { continue }
                withdrawn.insert(id)
                t.cancel()
            }
        case .userTranscript(let text, let final):
            if final { await toolbox.heard(text) }
            sink.yield(.userSaid(text, final: final))
        case .modelTranscript(let text):
            sink.yield(.modelSaid(text))
        case .audio(let data):
            sink.yield(.modelAudio(data))
        case .userSpeaking(let on):
            sink.yield(.userSpeaking(on))
        case .interrupted:
            sink.yield(.interrupted)
        case .turnComplete:
            sink.yield(.turnComplete)
        case .usage(let u):
            sink.yield(.usage(u))
        case .reconnecting(let attempt):
            await toolbox.setConnected(false)
            sink.yield(.reconnecting(attempt: attempt))
        case .resumed:
            await toolbox.setConnected(true)
            sink.yield(.resumed)
        case .warning(let code):
            sink.yield(.warning(code))
        }
    }

    /// Runs a call unless it ran (or runs) already.
    private func take(_ call: ToolCall) {
        if running[call.id] != nil || answeredSet.contains(call.id) {
            repeatedCalls += 1
            return
        }
        let toolbox = self.toolbox
        running[call.id] = Task { [weak self] in
            let result = await toolbox.handle(call)
            // The screen after the steps goes first, so the model reads
            // the result with it instead of asking `check`.
            if let frame = await toolbox.frameAfterSteps() { await self?.showAfterSteps(frame, of: call) }
            await self?.finished(call, result)
        }
    }

    private func showAfterSteps(_ frame: Frame, of call: ToolCall) async {
        if withdrawn.contains(call.id) || closed { return }
        try? await backend.sendAfterSteps(frame: frame, note: Self.afterStepsNote)
    }

    /// Sent with the frame taken after an `act` call's steps.
    public static let afterStepsNote = "[Screen after your act steps]"

    private func finished(_ call: ToolCall, _ result: JSONValue) async {
        running[call.id] = nil
        remember(call.id)
        if withdrawn.remove(call.id) != nil || closed { return }
        do {
            try await backend.reply(to: call, result)
        } catch {
            sink.yield(.warning("tool_reply_failed"))
        }
    }

    private func remember(_ id: String) {
        guard answeredSet.insert(id).inserted else { return }
        answered.append(id)
        if answered.count > 256 { answeredSet.remove(answered.removeFirst()) }
    }
}
