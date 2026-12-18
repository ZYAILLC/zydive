import Foundation
import TestSupport
import Testing

@testable import AppCore

/// The stale-frame age and radius come from `EngineLimits`: a changed limit
/// changes which commands are dropped as planned on an outdated screen.
@Suite struct StaleLimitsTests {
    /// A change next to (100, 200), one second after frame 1.
    static let change = PixelRect(x: 110, y: 190, width: 30, height: 30)

    static func store(_ clock: TestClock, _ limits: EngineLimits = EngineLimits()) async -> FrameStore {
        let store = FrameStore(clock: clock, limits: limits)
        await store.ingest(.frame(FakeScreen.frame(seq: 1, capturedAt: 0)))
        await store.ingest(.frame(FakeScreen.frame(seq: 2, capturedAt: 1, changed: change)))
        return store
    }

    @Test func theDefaultsAreUnchanged() {
        let limits = EngineLimits()
        #expect(limits.staleMs == 1500)
        #expect(limits.staleRadius == 48)
    }

    @Test func aShorterStaleAgeMakesAYoungerFrameStale() async {
        let clock = TestClock()
        var short = EngineLimits()
        short.staleMs = 500
        let custom = await Self.store(clock, short)
        let standard = await Self.store(clock)
        clock.advance(by: 1)  // frame 1 is 1000 ms old
        #expect(await custom.isStale(seq: 1, point: (100, 200), radius: 48))
        #expect(await !standard.isStale(seq: 1, point: (100, 200), radius: 48))
    }

    @Test func aLongerStaleAgeKeepsAnOlderFrame() async {
        let clock = TestClock()
        var long = EngineLimits()
        long.staleMs = 5000
        let custom = await Self.store(clock, long)
        let standard = await Self.store(clock)
        clock.advance(by: 3)  // frame 1 is 3000 ms old
        #expect(await !custom.isStale(seq: 1, point: (100, 200), radius: 48))
        #expect(await standard.isStale(seq: 1, point: (100, 200), radius: 48))
    }

    @Test func applyingLimitsChangesTheStaleAgeAndSurvivesAReset() async {
        let clock = TestClock()
        let store = await Self.store(clock)
        clock.advance(by: 1)
        #expect(await !store.isStale(seq: 1, point: (100, 200), radius: 48))
        var short = EngineLimits()
        short.staleMs = 500
        await store.apply(short)
        #expect(await store.isStale(seq: 1, point: (100, 200), radius: 48))
        await store.reset()
        #expect(await store.history.staleMs == 500)
    }

    /// A runner with these limits, a frame planned 2 s ago and a change at
    /// (110...140, 190...220) since.
    static func runner(_ limits: EngineLimits) async -> (CommandRunner, RecordingInput, Frame) {
        let clock = TestClock()
        let input = RecordingInput(clock: clock)
        let frames = FrameStore(clock: clock, limits: limits)
        let runner = CommandRunner(
            gate: SafetyGate(judge: nil, clock: clock), input: input, userGate: ScriptedUsers(), clock: clock,
            frames: frames, probe: FakeProbe(front: Harness.finder), limits: limits)
        let planned = FakeScreen.frame(seq: 1, capturedAt: 0)
        await frames.ingest(.frame(planned))
        clock.advance(by: 2)
        await frames.ingest(.frame(FakeScreen.frame(seq: 2, capturedAt: 2, changed: change)))
        return (runner, input, planned)
    }

    static func context(_ frame: Frame) -> RunContext {
        RunContext(
            mode: .background, target: CommandRunnerTests.Kit.target, app: Harness.finder, frame: frame, table: nil,
            taskText: "tidy up")
    }

    static let farClick = CommandParser.parse("click 240 200", width: 1280, height: 800)!.parsed!

    @Test func theDefaultRadiusLetsAClickPastItRun() async {
        let (runner, input, planned) = await Self.runner(EngineLimits())
        // 100 px right of the change: outside 48 px.
        let report = await runner.run(Self.farClick, context: Self.context(planned))
        #expect(report.performed)
        #expect(input.performedLines == ["click 240 200"])
    }

    @Test func aWiderRadiusDropsTheSameClickAsStale() async {
        var wide = EngineLimits()
        wide.staleRadius = 120
        let (runner, input, planned) = await Self.runner(wide)
        let report = await runner.run(Self.farClick, context: Self.context(planned))
        #expect(report.result.code == .staleTarget)
        #expect(input.calls.isEmpty)
    }

    @Test func applyingLimitsChangesTheRunnersRadius() async {
        let (runner, input, planned) = await Self.runner(EngineLimits())
        var wide = EngineLimits()
        wide.staleRadius = 120
        await runner.apply(wide)
        let report = await runner.run(Self.farClick, context: Self.context(planned))
        #expect(report.result.code == .staleTarget)
        #expect(input.calls.isEmpty)
    }

    @Test func theTaskEngineHandsItsLimitsToTheFramesAndTheRunner() async throws {
        var limits = EngineLimits()
        limits.staleMs = 4000
        limits.staleRadius = 120
        let h = try await Harness([.lines(#"done "nothing to do""#)], limits: limits)
        #expect(await h.frames.history.staleMs == 1500)
        #expect(await h.runner.staleRadius == 48)
        await h.show()
        await h.start("nothing")
        #expect(await h.frames.history.staleMs == 4000)
        #expect(await h.runner.staleRadius == 120)
        _ = await h.finish()
    }
}
