import AppCore
import ApplicationServices
import Foundation
import Providers
import Synchronization
import TestSupport

/// A live conversation with a real realtime model on the real FixtureApp.
///
/// The user's side is said by this Mac's voices into a stand-in microphone
/// at speaking pace, with silence in between as a microphone gives (nothing
/// is played and no microphone is opened). The model hears it, sees
/// FixtureApp only (its capture, password mask on), and acts through the
/// app's own live pipeline: `LiveRunner`, `LiveConversation` and
/// `LiveToolbox` with the one command runner and safety gate.
public enum RealtimeConversation {
    /// One thing the user does.
    public enum Turn: Sendable {
        /// Says this sentence.
        case say(String)
        /// Waits until `condition` holds, at most `seconds`.
        case until(String, seconds: Double, @Sendable (Probe) async -> Bool)
        /// Waits this long.
        case pause(Double)
    }

    /// What a turn condition and the check can read.
    public struct Probe: Sendable {
        public let log: @Sendable () -> [FixtureLogEntry]
        public let fields: @Sendable () async -> [String: String]
    }

    /// A conversation to hold and how to judge it.
    public struct Scenario: Sendable {
        public let name: String
        public let section: String
        public let language: TaskLanguage
        public let allows: Set<RiskKind>
        public let turns: [Turn]
        /// Problems with the result; empty means it passed.
        public let check: @Sendable (_ log: [FixtureLogEntry], _ fields: [String: String], _ modelSaid: [String]) -> [String]
    }

    /// What one conversation left behind.
    public struct Record: Sendable, Codable {
        public let name: String
        public let language: TaskLanguage
        public var problems: [String]
        public var passed: Bool { problems.isEmpty }
        /// What the vendor heard, final transcripts in order.
        public var heard: [String]
        /// The model's words, one entry per turn.
        public var modelSaid: [String]
        /// Steps the island would list, as shown.
        public var steps: [String]
        /// From the end of each sentence to the first step that followed, in seconds.
        public var firstStepAfterSpeech: [Double]
        /// From the end of each sentence to the model's first words, in seconds.
        public var firstWordsAfterSpeech: [Double]
        public var seconds: Double
        public var ended: String?
        public var tokens: Int
        /// FixtureApp's action log, one line per entry.
        public var log: [String]
        /// The element table the model's descriptions were matched in, at the start.
        public var elements: [String]
        /// Each tool call with the result the app sent back.
        public var calls: [String]
        /// Confirmations the island stand-in was asked for, and its answer.
        public var confirmations: [String]
        /// The quick check's calls: question, seconds and result.
        public var judgeCalls: [String] = []
        /// What happened after each sentence and when (vendor events, tool
        /// calls and replies, frames, steps).
        public var timeline: [String] = []
    }

    /// Holds `scenario` with `backend` (not yet connected).
    static func run(
        _ scenario: Scenario, backend: any LiveBackend, rig: LiveRig, island: BenchIsland,
        grounder: (any LiveGrounder)?, checker: (any LiveChecker)?
    ) async -> Record {
        let wiring = AgentWiring(
            clock: rig.clock, screen: rig.pump, frames: rig.frames, elements: rig.feed, probe: rig.probe, gate: rig.gate,
            runner: rig.runner, userGate: island)
        let toolbox = LiveToolbox(wiring: wiring, mode: { .background }, grounder: grounder, checker: checker)
        let timeline = Timeline()
        let recording = RecordingBackend(backend, timeline: timeline)
        let backend: any LiveBackend = recording
        let conversation = LiveConversation(backend: backend, toolbox: toolbox)
        let microphone = SpeakingMicrophone()
        let runner = LiveRunner(conversation: conversation, audio: microphone, frames: rig.frames, clock: rig.clock)
        let watch = Watch(timeline: timeline)
        let pump = Task { for await u in runner.updates { watch.add(u) } }
        let fixture = rig.fixture
        let ax = rig.ax
        let probe = Probe(
            log: { fixture.entries() },
            fields: {
                var fields: [String: String] = [:]
                for id in ["form-name", "form-city", "chat-input", "search-field"] {
                    if let e = ax.element(id), let v = ax.string(e, kAXValueAttribute as String) { fields[id] = v }
                }
                return fields
            })

        let started = Date()
        var problems: [String] = []
        var elements: [String] = []
        do {
            try await runner.start()
        } catch {
            problems.append("the conversation did not start: \(error)")
        }
        if problems.isEmpty {
            // The model sees the screen before anything is said.
            try? await Task.sleep(for: .seconds(2.5))
            let resolver = TargetResolver(frames: rig.frames, elements: rig.feed, grounder: nil, clock: rig.clock)
            if case .success(let (_, table?)) = await resolver.current() {
                elements = table.ordered.map { e in
                    "#\(e.id) \(e.role) " + [e.title, e.label, e.placeholder, e.identifier, e.value, e.ancestor]
                        .map { $0 ?? "-" }.joined(separator: " | ")
                }
            }
            for turn in scenario.turns {
                switch turn {
                case .say(let text):
                    do {
                        let samples = try Speaker.say(text, rate: backend.limits.audioSampleRate)
                        let ended = await microphone.speak(samples, rate: backend.limits.audioSampleRate)
                        watch.spoke(at: ended)
                        timeline.spoke(at: ended)
                    } catch {
                        problems.append("could not say “\(text)”: \(error)")
                    }
                case .until(let what, let seconds, let condition):
                    let deadline = Date().addingTimeInterval(seconds)
                    var met = await condition(probe)
                    while !met, Date() < deadline {
                        try? await Task.sleep(for: .milliseconds(250))
                        met = await condition(probe)
                    }
                    if !met { problems.append("never happened: \(what)") }
                case .pause(let seconds):
                    try? await Task.sleep(for: .seconds(seconds))
                }
                if await runner.endedBy != nil { break }
            }
            // Let the model finish what it is saying or doing (an answer to a
            // side question can come after the work), as a user would.
            let deadline = Date().addingTimeInterval(20)
            while watch.quietFor < 3, Date() < deadline { try? await Task.sleep(for: .milliseconds(250)) }
        }
        await runner.end()
        await pump.value
        let fields = await probe.fields()
        let said = watch.modelSaid
        problems += scenario.check(probe.log(), fields, said)
        if microphone.microphoneOpen { problems.append("the microphone stayed open") }
        let ended = await runner.endedBy
        if let ended, !ended.quietly { problems.append("the conversation ended: \(ended.rawValue)") }
        return Record(
            name: scenario.name, language: scenario.language, problems: problems, heard: watch.heard, modelSaid: said,
            steps: watch.steps, firstStepAfterSpeech: watch.firstStepAfterSpeech, firstWordsAfterSpeech: watch.firstWordsAfterSpeech,
            seconds: Date().timeIntervalSince(started), ended: ended?.rawValue, tokens: watch.tokens,
            log: probe.log().map { e in
                "\(e.kind) " + e.fields.filter { !["seq", "time", "kind", "lang"].contains($0.key) }
                    .sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.string ?? "\($0.value)")" }.joined(separator: " ")
            }, elements: elements, calls: recording.transcript,
            confirmations: zip(island.confirmations, island.reasons).map { c, why in
                "\(c.kind.rawValue) \(c.allowed ? "allowed" : "declined"): \(why)"
            }, timeline: timeline.lines)
    }

    /// What the island stand-in saw, with times.
    final class Watch: Sendable {
        private struct State {
            var heard: [String] = []
            var modelSaid: [String] = [""]
            var steps: [Int: String] = [:]
            var order: [Int] = []
            var spokeAt: [Date] = []
            var firstStep: [Int: Date] = [:]
            var firstWords: [Int: Date] = [:]
            var tokens = 0
            var lastActivity = Date()
        }

        private let state = Mutex(State())
        let timeline: Timeline

        init(timeline: Timeline = Timeline()) { self.timeline = timeline }

        func spoke(at date: Date) { state.withLock { $0.spokeAt.append(date) } }

        func add(_ u: LiveRunner.Update) {
            let now = Date()
            state.withLock { s in
                let turn = s.spokeAt.count - 1
                switch u {
                case .userSaid(let text, let final) where final: s.heard.append(text)
                case .modelSaid(let reply):
                    // The reply so far, not a piece of it.
                    s.modelSaid[s.modelSaid.count - 1] = reply
                    if turn >= 0, s.firstWords[turn] == nil { s.firstWords[turn] = now }
                case .turnComplete:
                    if !(s.modelSaid.last ?? "").isEmpty { s.modelSaid.append("") }
                case .engine(.step(let step)):
                    timeline.mark("step \(step.id) \(step.status) \(step.text)", at: now)
                    if s.steps[step.id] == nil { s.order.append(step.id) }
                    s.steps[step.id] = "\(step.text) [\(step.status)]"
                    if turn >= 0, s.firstStep[turn] == nil { s.firstStep[turn] = now }
                case .usage(let used): s.tokens += used.total
                default: break
                }
                s.lastActivity = now
            }
        }

        /// Seconds since the model last said or did anything.
        var quietFor: Double { Date().timeIntervalSince(state.withLock { $0.lastActivity }) }

        var heard: [String] { state.withLock { $0.heard } }
        var modelSaid: [String] { state.withLock { $0.modelSaid.filter { !$0.isEmpty } } }
        var steps: [String] { state.withLock { s in s.order.compactMap { s.steps[$0] } } }
        var tokens: Int { state.withLock { $0.tokens } }
        var firstStepAfterSpeech: [Double] {
            state.withLock { s in
                s.spokeAt.indices.compactMap { i in s.firstStep[i].map { $0.timeIntervalSince(s.spokeAt[i]) } }
            }
        }
        var firstWordsAfterSpeech: [Double] {
            state.withLock { s in
                s.spokeAt.indices.compactMap { i in s.firstWords[i].map { $0.timeIntervalSince(s.spokeAt[i]) } }
            }
        }
    }
}

/// When things happened in a conversation, for finding where time goes.
final class Timeline: Sendable {
    private let marks = Mutex<[(Date, String)]>([])
    private let spoken = Mutex<[Date]>([])

    func mark(_ label: String, at date: Date = Date()) { marks.withLock { $0.append((date, label)) } }
    func spoke(at date: Date) { spoken.withLock { $0.append(date) } }

    /// Each mark after the first sentence, as "sN +S.SS label": seconds from
    /// the end of the latest sentence before it.
    var lines: [String] {
        let said = spoken.withLock { $0 }
        return marks.withLock { $0 }.sorted { $0.0 < $1.0 }.compactMap { date, label in
            guard let i = said.lastIndex(where: { $0 <= date }) else { return nil }
            return "s\(i + 1) +\(String(format: "%.2f", date.timeIntervalSince(said[i]))) \(label)"
        }
    }
}

/// A microphone that delivers silence, and speech when told to, at speaking
/// pace (0.1 s pieces every 0.1 s), as a real one does. The model's voice
/// is counted, not played.
public final class SpeakingMicrophone: LiveAudioPort {
    private struct State {
        var onAudio: (@Sendable (Data) -> Void)?
        var queue: [Int16] = []
        var rate = 24_000
        var loop: Task<Void, Never>?
        var drained: [CheckedContinuation<Date, Never>] = []
        var voiceBytes = 0
        var interrupts = 0
    }

    private let state = Mutex(State())

    public init() {}

    public func start(inputRate: Int, outputRate: Int, onAudio: @escaping @Sendable (Data) -> Void) throws {
        state.withLock { s in
            s.onAudio = onAudio
            s.rate = inputRate
        }
        let loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        state.withLock { $0.loop = loop }
    }

    private func tick() {
        let (piece, deliver, done) = state.withLock { s -> ([Int16], (@Sendable (Data) -> Void)?, [CheckedContinuation<Date, Never>]) in
            let n = s.rate / 10
            var piece: [Int16]
            var done: [CheckedContinuation<Date, Never>] = []
            if s.queue.isEmpty {
                piece = [Int16](repeating: 0, count: n)
                done = s.drained
                s.drained = []
            } else {
                piece = Array(s.queue.prefix(n))
                s.queue.removeFirst(piece.count)
                if piece.count < n { piece += [Int16](repeating: 0, count: n - piece.count) }
            }
            return (piece, s.onAudio, done)
        }
        deliver?(piece.withUnsafeBytes { Data($0) })
        let now = Date()
        for c in done { c.resume(returning: now) }
    }

    /// Says `samples` (at `rate`) and returns when the last of it went out.
    func speak(_ samples: [Int16], rate: Int) async -> Date {
        await withCheckedContinuation { (c: CheckedContinuation<Date, Never>) in
            state.withLock { s in
                s.queue += samples
                s.drained.append(c)
            }
        }
    }

    public func play(_ pcm: Data) { state.withLock { $0.voiceBytes += pcm.count } }
    public func interrupt() { state.withLock { $0.interrupts += 1 } }

    public func stop() {
        let (loop, waiting) = state.withLock { s -> (Task<Void, Never>?, [CheckedContinuation<Date, Never>]) in
            defer {
                s.loop = nil
                s.onAudio = nil
                s.queue = []
                s.drained = []
            }
            return (s.loop, s.drained)
        }
        loop?.cancel()
        for c in waiting { c.resume(returning: Date()) }
    }

    public var microphoneOpen: Bool { state.withLock { $0.loop != nil } }
}

/// Passes everything through to the real backend and keeps each tool call
/// with the result the app sent back, to see why a step failed.
final class RecordingBackend: LiveBackend {
    final class Store: Sendable {
        struct State {
            var calls: [String: String] = [:]
            var order: [String] = []
            var results: [String: String] = [:]
        }

        let state = Mutex(State())
    }

    let inner: any LiveBackend
    private let store = Store()
    let events: AsyncThrowingStream<LiveEvent, any Error>

    let timeline: Timeline

    init(_ inner: any LiveBackend, timeline: Timeline = Timeline()) {
        self.inner = inner
        self.timeline = timeline
        let (stream, sink) = AsyncThrowingStream<LiveEvent, any Error>.makeStream()
        events = stream
        let store = self.store
        Task {
            var speaking = false
            do {
                for try await e in inner.events {
                    switch e {
                    case .toolCall(let call):
                        store.state.withLock { s in
                            s.calls[call.id] = "\(call.name) \(Self.text(call.arguments))"
                            s.order.append(call.id)
                        }
                        timeline.mark("call \(call.name)")
                    case .userSpeaking(let on): timeline.mark(on ? "vad start" : "vad stop")
                    case .userTranscript(_, let final) where final: timeline.mark("transcript")
                    case .modelTranscript, .audio:
                        if !speaking { timeline.mark("model speaks") }
                        speaking = true
                    case .turnComplete:
                        speaking = false
                        timeline.mark("turn done")
                    case .interrupted:
                        speaking = false
                        timeline.mark("interrupted")
                    default: break
                    }
                    sink.yield(e)
                }
                sink.finish()
            } catch {
                sink.finish(throwing: error)
            }
        }
    }

    static func text(_ v: JSONValue) -> String {
        (try? String(decoding: JSONEncoder().encode(v), as: UTF8.self)) ?? "?"
    }

    var limits: LiveLimits { inner.limits }
    func connect(instructions: String, tools: [ToolSpec]) async throws { try await inner.connect(instructions: instructions, tools: tools) }
    func send(audio: Data) async throws { try await inner.send(audio: audio) }
    func endAudio() async throws { try await inner.endAudio() }
    func send(frame: Frame, note: String?) async throws {
        try await inner.send(frame: frame, note: note)
        timeline.mark("frame \(frame.seq)")
    }
    func sendAfterSteps(frame: Frame, note: String) async throws {
        try await inner.sendAfterSteps(frame: frame, note: note)
        timeline.mark("frame \(frame.seq) after steps")
    }
    func send(text: String) async throws { try await inner.send(text: text) }
    func reply(to call: ToolCall, _ result: JSONValue) async throws {
        store.state.withLock { $0.results[call.id] = Self.text(result) }
        timeline.mark("reply \(call.name)")
        try await inner.reply(to: call, result)
    }
    func close() async { await inner.close() }

    /// Each call and its result, in order.
    var transcript: [String] {
        store.state.withLock { s in s.order.map { id in "\(s.calls[id] ?? "?") → \(s.results[id] ?? "(no result)")" } }
    }
}
