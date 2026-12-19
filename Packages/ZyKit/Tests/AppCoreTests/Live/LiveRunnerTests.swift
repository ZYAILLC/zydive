import Foundation
import TestSupport
import Testing

@testable import AppCore

/// A realtime backend for the runner: events in by hand; audio, frames and
/// texts it was sent are recorded. Nothing leaves the process.
final class RunnerBackend: LiveBackend {
    struct State {
        var audio: [Data] = []
        var frames: [UInt32] = []
        var texts: [String] = []
        var closed = false
        var connects = 0
    }

    let state = Guarded(State())
    let events: AsyncThrowingStream<LiveEvent, any Error>
    private let sink: AsyncThrowingStream<LiveEvent, any Error>.Continuation
    let limits: LiveLimits
    /// Set: `connect` waits until `releaseConnect()`.
    private let gate: Guarded<CheckedContinuation<Void, Never>?>?
    private let refuse: Bool

    struct Refused: Error {}
    struct Dropped: Error {}

    init(limits: LiveLimits = LiveLimits(maxFramesPerSecond: 0.5, audioSampleRate: 24_000, prefersCrops: true), holdConnect: Bool = false, refuse: Bool = false) {
        self.limits = limits
        gate = holdConnect ? Guarded(nil) : nil
        self.refuse = refuse
        (events, sink) = AsyncThrowingStream.makeStream()
    }

    func connect(instructions: String, tools: [ToolSpec]) async throws {
        state.withLock { $0.connects += 1 }
        if let gate {
            await withCheckedContinuation { c in gate.withLock { $0 = c } }
        }
        if refuse { throw Refused() }
    }

    func releaseConnect() async -> Bool {
        guard let gate else { return false }
        guard await realTimeUntil({ gate.withLock { $0 != nil } }) else { return false }
        gate.withLock { $0 }?.resume()
        return true
    }

    func send(audio: Data) async throws { state.withLock { $0.audio.append(audio) } }
    func send(frame: Frame, note: String?) async throws { state.withLock { $0.frames.append(frame.seq) } }
    func send(text: String) async throws { state.withLock { $0.texts.append(text) } }
    func reply(to call: ToolCall, _ result: JSONValue) async throws {}

    func close() async {
        state.withLock { $0.closed = true }
        sink.finish()
    }

    func emit(_ e: LiveEvent) { sink.yield(e) }
    func fail() { sink.finish(throwing: Dropped()) }

    var audio: [Data] { state.withLock { $0.audio } }
    var frames: [UInt32] { state.withLock { $0.frames } }
    var closed: Bool { state.withLock { $0.closed } }
}

/// The audio pipeline without a device: a microphone the test speaks into
/// by hand and a speaker that records what it was given, when it was cut
/// off (on a monotonic clock) and whether the microphone is held.
final class FakeAudioPort: LiveAudioPort {
    struct State {
        var started: [(input: Int, output: Int)] = []
        var played: [Data] = []
        var interrupts: [ContinuousClock.Instant] = []
        var stops = 0
        var micOpen = false
        var onAudio: (@Sendable (Data) -> Void)?
    }

    let state = Guarded(State())
    let failStart: Bool

    struct NoMicrophone: Error {}

    init(failStart: Bool = false) { self.failStart = failStart }

    func start(inputRate: Int, outputRate: Int, onAudio: @escaping @Sendable (Data) -> Void) throws {
        if failStart { throw NoMicrophone() }
        state.withLock {
            $0.started.append((inputRate, outputRate))
            $0.micOpen = true
            $0.onAudio = onAudio
        }
    }

    func play(_ pcm: Data) { state.withLock { $0.played.append(pcm) } }

    func interrupt() {
        let now = ContinuousClock.now
        state.withLock { $0.interrupts.append(now) }
    }

    func stop() {
        state.withLock {
            $0.stops += 1
            $0.micOpen = false
            $0.onAudio = nil
        }
    }

    var microphoneOpen: Bool { state.withLock { $0.micOpen } }

    /// The user says something into the microphone.
    func speak(_ data: Data) {
        let deliver = state.withLock { $0.onAudio }
        deliver?(data)
    }

    var played: [Data] { state.withLock { $0.played } }
    var interruptCount: Int { state.withLock { $0.interrupts.count } }
    var stops: Int { state.withLock { $0.stops } }
}

/// Collects the runner's updates.
final class UpdateLog: Sendable {
    private let items = Guarded<[LiveRunner.Update]>([])
    private let task: Task<Void, Never>

    init(_ stream: AsyncStream<LiveRunner.Update>) {
        let items = self.items
        task = Task {
            for await u in stream { items.withLock { $0.append(u) } }
        }
    }

    var all: [LiveRunner.Update] { items.withLock { $0 } }

    var ended: LiveEnd? {
        for u in all { if case .ended(let r) = u { return r } }
        return nil
    }

    var stoppedCount: Int { all.filter { if case .modelStopped = $0 { true } else { false } }.count }
}

@Suite struct LiveRunnerTests {
    static let voice = Data(repeating: 1, count: 4_800)  // 0.1 s at 24 kHz

    struct Running {
        let rig: LiveRig
        let backend: RunnerBackend
        let audio: FakeAudioPort
        let runner: LiveRunner
        let log: UpdateLog
    }

    func running(
        _ backend: RunnerBackend = RunnerBackend(), audio: FakeAudioPort = FakeAudioPort(), frames: Bool = false,
        quietLimit: Double = 600, spoken: Bool = true
    ) async throws -> Running {
        let rig = LiveRig()
        let conversation = LiveConversation(backend: backend, toolbox: rig.toolbox, spoken: spoken)
        let runner = LiveRunner(
            conversation: conversation, audio: audio, frames: frames ? rig.frames : nil, clock: rig.clock,
            options: LiveRunner.Options(quietLimit: quietLimit, playVoice: spoken))
        let log = UpdateLog(runner.updates)
        try await runner.start()
        return Running(rig: rig, backend: backend, audio: audio, runner: runner, log: log)
    }

    // MARK: text replies

    @Test func withSpokenRepliesOffNothingIsPlayedAndTheWordsStillShow() async throws {
        let r = try await running(spoken: false)
        r.backend.emit(.audio(Self.voice))
        r.backend.emit(.modelTranscript("没找到这个应用"))
        #expect(
            await realTimeUntil {
                r.log.all.contains { if case .modelSaid("没找到这个应用") = $0 { true } else { false } }
            })
        #expect(r.audio.played.isEmpty)
        await r.runner.end()
    }

    @Test func theInstructionsSayWhetherRepliesAreSpokenAndHowToOpenApps() {
        let spoken = LiveTools.instructions(spoken: true)
        let written = LiveTools.instructions(spoken: false)
        #expect(spoken == LiveTools.instructions)
        #expect(written.contains("shown as text on screen and are not spoken"))
        #expect(!spoken.contains("are not spoken"))
        for text in [spoken, written] {
            #expect(text.contains(#"open "Notes""#))
            #expect(text.contains("Never open an app the user did not ask for"))
            #expect(text.contains("Words do nothing by themselves"))
            #expect(text.contains("Never type an address into a browser's address bar"))
            #expect(text.contains("on_screen"))
            #expect(text.contains("Never click the Dock"))
            #expect(text.contains("your reply starts with the tool call"))
            // Other voices in the room are not requests.
            #expect(text.contains("the clear voice closest to the microphone"))
            #expect(text.contains("Other voices in the room"))
        }
    }

    // MARK: barge-in

    @Test func whenTheUserStartsTalkingTheModelsVoiceStopsAndStaysQuietUntilTheyFinish() async throws {
        let r = try await running()
        for _ in 0..<3 { r.backend.emit(.audio(Self.voice)) }
        #expect(await realTimeUntil { r.audio.played.count == 3 })
        #expect(r.audio.interruptCount == 0)

        r.backend.emit(.userSpeaking(true))
        #expect(await realTimeUntil { r.audio.interruptCount == 1 })
        // The rest of the old reply, still arriving, is not played.
        r.backend.emit(.audio(Self.voice))
        r.backend.emit(.audio(Self.voice))
        r.backend.emit(.userSpeaking(false))
        r.backend.emit(.audio(Self.voice))  // the next reply
        #expect(await realTimeUntil { r.audio.played.count == 4 })
        #expect(await r.runner.metrics.voiceDropped == 2)
        #expect(await r.runner.metrics.interruptions == 1)
        #expect(r.log.stoppedCount == 1)
        await r.runner.end()
    }

    @Test func aReplyTheVendorCutShortStopsSoundingToo() async throws {
        let r = try await running()
        r.backend.emit(.audio(Self.voice))
        r.backend.emit(.modelTranscript("Sure, opening"))
        r.backend.emit(.interrupted)
        #expect(await realTimeUntil { r.audio.interruptCount == 1 })
        #expect(await realTimeUntil { r.log.stoppedCount == 1 })
        await r.runner.end()
    }

    /// Interruption latency through the whole fake pipeline: from the moment
    /// the backend reports that the user started talking (the vendor's
    /// voice activity event) until the speaker was told to stop. The
    /// network and the vendor's own detection come on top in real use.
    @Test func interruptionLatencyIsMeasuredOnTheFakePipeline() async throws {
        let r = try await running()
        var latencies: [Double] = []
        for i in 0..<200 {
            r.backend.emit(.audio(Self.voice))
            #expect(await realTimeUntil { r.audio.played.count == i + 1 })
            let before = r.audio.interruptCount
            let t0 = ContinuousClock.now
            r.backend.emit(.userSpeaking(true))
            #expect(await realTimeUntil { r.audio.interruptCount == before + 1 })
            let at = r.audio.state.withLock { $0.interrupts.last! }
            latencies.append(Double((at - t0).components.attoseconds) / 1e15 + Double((at - t0).components.seconds) * 1000)
            r.backend.emit(.userSpeaking(false))
        }
        latencies.sort()
        let p50 = latencies[latencies.count / 2]
        let p95 = latencies[latencies.count * 95 / 100]
        let worst = latencies.last!
        print(String(format: "MEASURED live barge-in (fake pipeline, n=%d): p50 %.3f ms, p95 %.3f ms, max %.3f ms", latencies.count, p50, p95, worst))
        // Far below the ~100 ms people notice; a loaded test machine still fits.
        #expect(p95 < 50, "p95 \(p95) ms")
        #expect(await r.runner.metrics.interruptions == 200)
        await r.runner.end()
    }

    // MARK: the microphone is released

    enum Ending: CaseIterable, CustomTestStringConvertible {
        case endButton, stopSwitch, connectionLost, quiet

        var testDescription: String { "\(self)" }
        var expected: LiveEnd {
            switch self {
            case .endButton: .byUser
            case .stopSwitch: .stopped
            case .connectionLost: .lost
            case .quiet: .quiet
            }
        }
    }

    @Test(arguments: Ending.allCases)
    func everyEndReleasesTheMicrophone(_ ending: Ending) async throws {
        let r = try await running(quietLimit: 600)
        #expect(r.audio.microphoneOpen)
        r.audio.speak(Data([1, 0, 2, 0]))
        #expect(await realTimeUntil { r.backend.audio.count == 1 })
        switch ending {
        case .endButton:
            await r.runner.end()
        case .stopSwitch:
            _ = r.rig.stopSwitch.trip(.stopButton)
        case .connectionLost:
            r.backend.fail()
        case .quiet:
            #expect(await r.rig.clock.waitForSleepers(1))
            r.rig.clock.advance(by: 600)
        }
        #expect(await realTimeUntil { r.log.ended != nil })
        #expect(r.log.ended == ending.expected)
        #expect(await r.runner.endedBy == ending.expected)
        #expect(r.audio.stops >= 1)
        #expect(!r.audio.microphoneOpen)
        // Nothing the microphone might still hand over reaches the vendor.
        r.audio.speak(Data([3, 0]))
        try await Task.sleep(nanoseconds: 20_000_000)
        #expect(r.backend.audio.count == 1)
        #expect(r.backend.closed)
        #expect(await !r.runner.isRunning)
    }

    @Test func talkingOrActingKeepsTheConversationGoingPastTheQuietLimit() async throws {
        let r = try await running(quietLimit: 600)
        #expect(await r.rig.clock.waitForSleepers(1))
        r.rig.clock.advance(by: 300)
        r.backend.emit(.userTranscript("open the second tab", final: true))
        #expect(await realTimeUntil { r.log.all.contains { if case .userSaid(_, true) = $0 { true } else { false } } })
        // The watchdog wakes at 600, finds the last words at 300 and waits on.
        #expect(await r.rig.clock.waitForSleepers(1))
        r.rig.clock.advance(by: 300)
        #expect(await r.rig.clock.waitForSleepers(1))
        #expect(r.log.ended == nil)
        #expect(r.audio.microphoneOpen)
        r.rig.clock.advance(by: 300)
        #expect(await realTimeUntil { r.log.ended == .quiet })
        #expect(!r.audio.microphoneOpen)
    }

    @Test func theModelTalkingAloneDoesNotKeepItGoing() async throws {
        let r = try await running(quietLimit: 600)
        #expect(await r.rig.clock.waitForSleepers(1))
        r.rig.clock.advance(by: 500)
        r.backend.emit(.audio(Self.voice))
        r.backend.emit(.modelTranscript("Anything else?"))
        #expect(await realTimeUntil { r.audio.played.count == 1 })
        r.rig.clock.advance(by: 100)
        #expect(await realTimeUntil { r.log.ended == .quiet })
    }

    @Test func aMicrophoneThatCannotOpenEndsItAndClosesTheConnection() async throws {
        let rig = LiveRig()
        let backend = RunnerBackend()
        let audio = FakeAudioPort(failStart: true)
        let runner = LiveRunner(
            conversation: LiveConversation(backend: backend, toolbox: rig.toolbox), audio: audio, frames: nil,
            clock: rig.clock)
        let log = UpdateLog(runner.updates)
        await #expect(throws: FakeAudioPort.NoMicrophone.self) { try await runner.start() }
        #expect(await realTimeUntil { log.ended == .microphoneFailed })
        #expect(backend.closed)
        #expect(!audio.microphoneOpen)
    }

    @Test func aRefusedConnectionNeverOpensTheMicrophone() async throws {
        let rig = LiveRig()
        let backend = RunnerBackend(refuse: true)
        let audio = FakeAudioPort()
        let runner = LiveRunner(
            conversation: LiveConversation(backend: backend, toolbox: rig.toolbox), audio: audio, frames: nil,
            clock: rig.clock)
        let log = UpdateLog(runner.updates)
        await #expect(throws: RunnerBackend.Refused.self) { try await runner.start() }
        #expect(await realTimeUntil { log.ended == .refused })
        #expect(audio.state.withLock { $0.started.isEmpty })
    }

    @Test func endingWhileConnectingNeverOpensTheMicrophone() async throws {
        let rig = LiveRig()
        let backend = RunnerBackend(holdConnect: true)
        let audio = FakeAudioPort()
        let runner = LiveRunner(
            conversation: LiveConversation(backend: backend, toolbox: rig.toolbox), audio: audio, frames: nil,
            clock: rig.clock)
        let log = UpdateLog(runner.updates)
        let starting = Task { try await runner.start() }
        #expect(await realTimeUntil { backend.state.withLock { $0.connects == 1 } })
        await runner.end()
        #expect(await backend.releaseConnect())
        _ = try? await starting.value
        #expect(await realTimeUntil { log.ended == .byUser })
        #expect(audio.state.withLock { $0.started.isEmpty })
        #expect(!audio.microphoneOpen)
    }

    /// Esc twice (or Stop) while the island still shows "connecting": the
    /// stop reaches the conversation before the connection is up, so the
    /// backend is closed at once, the microphone never opens, and the
    /// conversation ends as stopped once the connect returns.
    @Test(arguments: [false, true])
    func theStopSwitchWhileConnectingEndsItBeforeTheMicrophoneOpens(connectFailsAfterwards: Bool) async throws {
        let rig = LiveRig()
        let backend = RunnerBackend(holdConnect: true, refuse: connectFailsAfterwards)
        let audio = FakeAudioPort()
        let runner = LiveRunner(
            conversation: LiveConversation(backend: backend, toolbox: rig.toolbox), audio: audio, frames: rig.frames,
            clock: rig.clock)
        let log = UpdateLog(runner.updates)
        let starting = Task { try await runner.start() }
        #expect(await realTimeUntil { backend.state.withLock { $0.connects == 1 } })
        await rig.stopSwitch.trip(.stopButton)?.value
        // The stop reached the conversation while it was connecting.
        #expect(await realTimeUntil { backend.closed }, "the backend is closed while connecting")
        #expect(await backend.releaseConnect())
        await #expect(throws: Never.self) { try await starting.value }
        #expect(await realTimeUntil { log.ended != nil })
        #expect(log.ended == .stopped)
        #expect(await runner.endedBy == .stopped)
        #expect(audio.state.withLock { $0.started.isEmpty }, "the microphone never opened")
        #expect(!audio.microphoneOpen)
        #expect(backend.closed)
        #expect(await !runner.isRunning)
        // Nothing is sent afterwards, not even a screen frame.
        await rig.show(TargetFixtures.mailEnglish)
        try await Task.sleep(nanoseconds: 20_000_000)
        #expect(backend.frames.isEmpty && backend.audio.isEmpty)
        #expect(!log.all.contains { if case .connected = $0 { true } else { false } })
    }

    /// A stop switch that already tripped (and was not rearmed) never lets a
    /// conversation connect at all.
    @Test func aTrippedStopSwitchNeverConnects() async throws {
        let rig = LiveRig()
        await rig.stopSwitch.trip(.stopButton)?.value
        let backend = RunnerBackend()
        let audio = FakeAudioPort()
        let runner = LiveRunner(
            conversation: LiveConversation(backend: backend, toolbox: rig.toolbox), audio: audio, frames: nil,
            clock: rig.clock)
        let log = UpdateLog(runner.updates)
        try await runner.start()
        #expect(await realTimeUntil { log.ended == .stopped })
        #expect(backend.state.withLock { $0.connects } == 0)
        #expect(audio.state.withLock { $0.started.isEmpty })
        #expect(backend.closed)
    }

    // MARK: what goes to the vendor

    @Test func theMicrophoneGoesToTheVendorInOrderAtItsRates() async throws {
        let backend = RunnerBackend(
            limits: LiveLimits(maxFramesPerSecond: 1, audioSampleRate: 16_000, outputSampleRate: 24_000, prefersCrops: false))
        let r = try await running(backend)
        let started = r.audio.state.withLock { $0.started }
        #expect(started.count == 1)
        #expect(started.first?.input == 16_000)
        #expect(started.first?.output == 24_000)
        let pieces = (0..<50).map { Data([UInt8($0), 0]) }
        for p in pieces { r.audio.speak(p) }
        #expect(await realTimeUntil { r.backend.audio.count == 50 })
        #expect(r.backend.audio == pieces)
        await r.runner.end()
    }

    @Test func newScreenFramesGoToTheVendorAndHeldOnesDoNot() async throws {
        let r = try await running(frames: true)
        await r.rig.show(TargetFixtures.mailEnglish)
        #expect(await realTimeUntil { r.backend.frames == [1] })
        await r.rig.show(TargetFixtures.mailEnglish)
        #expect(await realTimeUntil { r.backend.frames == [1, 2] })
        await r.rig.frames.ingest(.held(.cannotMask))
        try await Task.sleep(nanoseconds: 20_000_000)
        #expect(r.backend.frames == [1, 2])
        await r.runner.end()
    }

    /// The frame already in the store when the conversation starts goes
    /// through the same check as every later one: while capture is held it
    /// is not sent; the next frame after the hold is.
    @Test func theFirstFrameIsNotSentWhileCaptureIsHeld() async throws {
        let rig = LiveRig()
        await rig.show(TargetFixtures.mailEnglish)
        await rig.frames.ingest(.held(.cannotMask))
        let backend = RunnerBackend()
        let runner = LiveRunner(
            conversation: LiveConversation(backend: backend, toolbox: rig.toolbox), audio: FakeAudioPort(), frames: rig.frames,
            clock: rig.clock)
        try await runner.start()
        try await Task.sleep(nanoseconds: 30_000_000)
        #expect(backend.frames.isEmpty, "held: the frame already there is not sent")
        #expect(await runner.metrics.framesSent == 0)
        await rig.show(TargetFixtures.mailEnglish)  // a new frame: the hold is over
        #expect(await realTimeUntil { backend.frames == [2] })
        await runner.end()
    }

    @Test func reconnectingCutsTheVoiceAndIsReported() async throws {
        let r = try await running()
        r.backend.emit(.audio(Self.voice))
        r.backend.emit(.reconnecting(attempt: 1))
        #expect(await realTimeUntil { r.audio.interruptCount == 1 })
        r.backend.emit(.resumed)
        #expect(await realTimeUntil { r.log.all.contains { if case .resumed = $0 { true } else { false } } })
        #expect(r.log.all.contains { if case .reconnecting(1) = $0 { true } else { false } })
        await r.runner.end()
    }

    @Test func theReplyTextAddsUpAndUsageIsTotalled() async throws {
        let r = try await running()
        r.backend.emit(.modelTranscript("Opening "))
        r.backend.emit(.modelTranscript("Mail now."))
        r.backend.emit(.usage(LiveUsage(inputAudio: 10, outputAudio: 5)))
        r.backend.emit(.usage(LiveUsage(inputAudio: 3)))
        #expect(await realTimeUntil {
            r.log.all.contains { if case .usage(let u) = $0 { u.total == 18 } else { false } }
        })
        #expect(r.log.all.contains { if case .modelSaid("Opening Mail now.") = $0 { true } else { false } })
        await r.runner.end()
    }
}

@Suite struct LivePlanTests {
    static let defaults = ["openai": "gpt-realtime-2.1", "gemini": "gemini-live-1"]

    @Test func theUsersChoiceWinsWhenItsVendorHasARealtimeModel() {
        let plan = LivePlan.choose(
            setting: ModelChoice(vendor: "gemini", model: "gemini-live-2"), savedKeys: ["openai"], defaults: Self.defaults)
        #expect(plan == LivePlan(vendor: "gemini", model: "gemini-live-2"))
    }

    @Test func otherwiseTheFirstVendorWithAKeyAndItsDefaultModel() {
        #expect(LivePlan.choose(setting: nil, savedKeys: ["gemini", "openai"], defaults: Self.defaults)?.vendor == "openai")
        #expect(LivePlan.choose(setting: nil, savedKeys: ["gemini"], defaults: Self.defaults) == LivePlan(vendor: "gemini", model: "gemini-live-1"))
        // A choice of a vendor without realtime is passed over.
        #expect(
            LivePlan.choose(setting: ModelChoice(vendor: "anthropic", model: "x"), savedKeys: ["gemini"], defaults: Self.defaults)?
                .vendor == "gemini")
    }

    @Test func withoutAnyKeyThereIsNoPlan() {
        #expect(LivePlan.choose(setting: nil, savedKeys: ["anthropic", "deepseek"], defaults: Self.defaults) == nil)
    }
}

@Suite struct DelegatedLiveTaskEventTests {
    /// The island shows a delegated task's steps and confirmations: every
    /// event of the task reaches the listener, the end included.
    @Test func aDelegatedTasksEventsReachTheListener() async {
        let rig = await AgentSessionTests.Rig()
        await rig.showFrame()
        let planner = FakePlanner([.lines("done \"Sorted 8 files\"")], clock: rig.clock)
        let heard = Guarded<[EngineEvent]>([])
        let tasks = SessionLiveTasks(
            session: rig.session, request: { rig.request($0, models: AgentSessionTests.models(planner)) },
            onEvent: { e in heard.withLock { $0.append(e) } })
        guard case .started(let finished) = await tasks.delegate("sort the screenshots by date") else {
            Issue.record("not started")
            return
        }
        let outcome = Task { await finished() }
        var t = 0.0
        while t < 120, await rig.session.isRunning {
            await rig.clock.advance(by: 0.05, step: 0.05)
            try? await Task.sleep(nanoseconds: 100_000)
            t += 0.05
        }
        _ = await outcome.value
        let events = heard.withLock { $0 }
        #expect(events.contains { if case .state(.working) = $0 { true } else { false } })
        #expect(events.contains { if case .finished(let o) = $0 { o.summary == "Sorted 8 files" } else { false } })
    }
}
