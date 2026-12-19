import Foundation

/// Why a live conversation ended.
public enum LiveEnd: String, Hashable, Sendable, CaseIterable {
    /// The user pressed End (or the live shortcut, or the menu item).
    case byUser
    /// The process-wide stop (Esc twice, Stop, quitting).
    case stopped
    /// Nobody talked and nothing ran for `LiveRunner.Options.quietLimit`.
    case quiet
    /// The vendor ended the session and it could not be resumed.
    case lost
    /// The microphone is not allowed (System Settings > Privacy & Security).
    case microphone
    /// The microphone is allowed but did not open (the device or its audio
    /// setup failed).
    case microphoneFailed
    /// No realtime vendor is set up (no key for one that has a realtime model).
    case unavailable
    /// The vendor refused to start (key, consent, model, network).
    case refused

    /// Ends the user asked for leave nothing to read on the island.
    public var quietly: Bool { self == .byUser || self == .stopped }
}

/// Runs one live conversation end to end: the microphone into the
/// backend, the model's voice out to the speaker, screen frames in, the
/// conversation's updates out to the interface.
///
/// - Barge-in: when the user starts talking, the model's voice stops at
///   once (`LiveAudioPort.interrupt`), before anything else is done with the
///   event, and pieces of voice that still arrive while the user talks are
///   dropped.
/// - The microphone is released on every end (End, the stop switch, a lost
///   connection, the quiet limit): the port's `stop()` is the first thing
///   an end does.
/// - After `quietLimit` seconds without the user talking and without an
///   action, the conversation ends by itself.
public actor LiveRunner {
    public struct Options: Sendable {
        /// Seconds without the user talking and without any action before
        /// the conversation ends by itself.
        public var quietLimit: Double
        /// False: the model's voice is not played (its words still show).
        public var playVoice: Bool

        public init(quietLimit: Double = 600, playVoice: Bool = true) {
            self.quietLimit = quietLimit
            self.playVoice = playVoice
        }
    }

    /// What the interface hears.
    public enum Update: Sendable {
        /// The session is open; the microphone is on.
        case connected
        /// Steps, confirmations, messages and drawings of the tools.
        case engine(EngineEvent)
        /// The user started (true) or stopped talking.
        case userSpeaking(Bool)
        /// What the user said so far (`final` once the sentence is whole).
        case userSaid(String, final: Bool)
        /// The model's current reply so far.
        case modelSaid(String)
        /// A piece of the model's voice of this many seconds was queued.
        case modelVoice(seconds: Double)
        /// The model's voice was cut off (the user talked over it).
        case modelStopped
        case turnComplete
        case reconnecting(attempt: Int)
        case resumed
        /// Tokens used so far in this conversation.
        case usage(LiveUsage)
        case ended(LiveEnd)
    }

    /// Counts for tests and the developer log.
    public struct Metrics: Hashable, Sendable {
        /// Times the model's voice was cut off.
        public var interruptions = 0
        /// Pieces of the model's voice dropped because the user was talking.
        public var voiceDropped = 0
        /// Microphone pieces handed to the backend.
        public var audioSent = 0
        /// Screen frames handed to the backend.
        public var framesSent = 0
    }

    private enum State { case idle, starting, running, ended }

    let conversation: LiveConversation
    let audio: any LiveAudioPort
    let frames: FrameStore?
    let clock: any SessionClock
    let options: Options
    public nonisolated let updates: AsyncStream<Update>
    private let sink: AsyncStream<Update>.Continuation

    private var state = State.idle
    private var pumps: [Task<Void, Never>] = []
    private var micSink: AsyncStream<Data>.Continuation?
    private var userSpeaking = false
    private var modelVoiceQueued = false
    private var reply = ""
    private var usage = LiveUsage()
    private var lastActivity = 0.0
    public private(set) var metrics = Metrics()
    public private(set) var endedBy: LiveEnd?

    public init(
        conversation: LiveConversation, audio: any LiveAudioPort, frames: FrameStore?, clock: any SessionClock,
        options: Options = Options()
    ) {
        self.conversation = conversation
        self.audio = audio
        self.frames = frames
        self.clock = clock
        self.options = options
        (updates, sink) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
    }

    /// Connects, then opens the microphone and starts sending. Throws what
    /// the backend's connect throws (the conversation then ended with
    /// `.refused`), or the port's error (ended with `.microphone`).
    ///
    /// The process-wide stop reaches the conversation from before it
    /// connects: tripped while connecting (or already tripped), the
    /// conversation ends with `.stopped`, the backend is closed and the
    /// microphone never opens.
    public func start() async throws {
        guard state == .idle else { return }
        state = .starting
        let stopSwitch = conversation.toolbox.wiring.stopSwitch
        let trips = stopSwitch?.tripCount
        func stopped() -> Bool {
            guard let stopSwitch else { return false }
            return stopSwitch.isStopped || stopSwitch.tripCount != trips
        }
        await conversation.attachStopSwitch()
        guard !stopped() else {
            await finish(.stopped)
            return
        }
        do {
            try await conversation.start()
        } catch {
            if stopped() {
                await finish(.stopped)
                return
            }
            await finish(.refused)
            throw error
        }
        // Ended (End, the stop switch) while connecting: the microphone never opens.
        let closed = await conversation.isClosed
        if stopped() || closed { await finish(.stopped) }
        guard state == .starting else { return }
        let backend = conversation.backend
        let limits = backend.limits
        let (mic, micSink) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(400))
        self.micSink = micSink
        do {
            try audio.start(inputRate: limits.audioSampleRate, outputRate: limits.outputSampleRate) { micSink.yield($0) }
        } catch {
            await finish(.microphoneFailed)
            throw error
        }
        state = .running
        lastActivity = clock.now()
        sink.yield(.connected)
        let updates = conversation.updates
        pumps.append(
            Task { [weak self] in
                for await u in updates {
                    guard let self else { return }
                    await self.on(u)
                }
            })
        pumps.append(
            Task { [weak self] in
                for await piece in mic {
                    do { try await backend.send(audio: piece) } catch { continue }
                    await self?.countAudio()
                }
            })
        if let frames {
            pumps.append(Task { [weak self] in await self?.sendFrames(frames, to: backend) })
        }
        pumps.append(Task { [weak self] in await self?.watchQuiet() })
    }

    /// The user ended the conversation.
    public func end() async {
        await finish(.byUser)
    }

    /// Text the user typed, for the model.
    public func send(text: String) async {
        guard state == .running else { return }
        lastActivity = clock.now()
        try? await conversation.backend.send(text: text)
    }

    public var isRunning: Bool { state == .running || state == .starting }

    // MARK: inside

    private func on(_ u: LiveConversation.Update) async {
        guard state == .running else { return }
        switch u {
        case .userSpeaking(true):
            // First: the model's voice stops now.
            cutVoice()
            userSpeaking = true
            lastActivity = clock.now()
            sink.yield(.userSpeaking(true))
        case .userSpeaking(false):
            userSpeaking = false
            sink.yield(.userSpeaking(false))
        case .interrupted:
            cutVoice()
            reply = ""
        case .modelAudio(let pcm):
            guard options.playVoice else { return }
            guard !userSpeaking else {
                metrics.voiceDropped += 1
                return
            }
            audio.play(pcm)
            modelVoiceQueued = true
            let rate = Double(conversation.backend.limits.outputSampleRate)
            sink.yield(.modelVoice(seconds: rate > 0 ? Double(pcm.count / 2) / rate : 0))
        case .modelSaid(let piece):
            reply += piece
            if reply.count > 600 { reply = String(reply.suffix(400)) }
            sink.yield(.modelSaid(reply))
        case .turnComplete:
            reply = ""
            sink.yield(.turnComplete)
        case .userSaid(let text, let final):
            lastActivity = clock.now()
            // A whole sentence means the user stopped, even if the vendor
            // never said so.
            if final { userSpeaking = false }
            sink.yield(.userSaid(text, final: final))
        case .engine(let e):
            if case .step = e { lastActivity = clock.now() }
            sink.yield(.engine(e))
        case .usage(let used):
            usage = usage + used
            sink.yield(.usage(usage))
        case .reconnecting(let attempt):
            cutVoice()
            userSpeaking = false
            sink.yield(.reconnecting(attempt: attempt))
        case .resumed:
            sink.yield(.resumed)
        case .warning:
            break
        case .ended(let how):
            switch how {
            // Not by `end()` (that ends here first): the stop switch.
            case .closed: await finish(.stopped)
            case .failed: await finish(.lost)
            }
        }
    }

    private func cutVoice() {
        audio.interrupt()
        guard modelVoiceQueued else { return }
        modelVoiceQueued = false
        metrics.interruptions += 1
        sink.yield(.modelStopped)
    }

    private func countAudio() { metrics.audioSent += 1 }

    private func sendFrames(_ store: FrameStore, to backend: any LiveBackend) async {
        var version = await store.version
        var lastSeq: UInt32?
        // The frame already there goes first, unless capture is held now
        // (the same check as every later frame).
        if await !store.isHeld, let first = await store.latest {
            lastSeq = first.seq
            if (try? await backend.send(frame: first, note: nil)) != nil { metrics.framesSent += 1 }
        } else {
            lastSeq = await store.latest?.seq
        }
        while !Task.isCancelled {
            version = await store.waitForUpdate(after: version, timeout: nil)
            guard !Task.isCancelled, state == .running else { return }
            guard await !store.isHeld, let frame = await store.latest, frame.seq != lastSeq else { continue }
            lastSeq = frame.seq
            do {
                try await backend.send(frame: frame, note: nil)
                metrics.framesSent += 1
            } catch {
                continue
            }
        }
    }

    private func watchQuiet() async {
        while !Task.isCancelled, state == .running {
            let left = lastActivity + options.quietLimit - clock.now()
            if left <= 0 {
                await finish(.quiet)
                return
            }
            do { try await clock.sleep(seconds: left) } catch { return }
        }
    }

    private func finish(_ how: LiveEnd) async {
        guard state != .ended else { return }
        state = .ended
        endedBy = how
        // The microphone goes first, whatever else is still to do.
        audio.stop()
        micSink?.finish()
        micSink = nil
        for p in pumps { p.cancel() }
        pumps = []
        await conversation.close()
        // Also after the vendor ended it (the conversation did not close the
        // backend then): no reconnect may linger.
        await conversation.backend.close()
        sink.yield(.ended(how))
        sink.finish()
    }
}
