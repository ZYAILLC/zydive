import Foundation
import Synchronization
import TestSupport
import Testing

@testable import AppCore

/// What happens after the model writes `done`: the checks in order, and
/// what no verdict means.
@Suite struct CompletionCheckTests {
    static func reacting(_ h: Harness) {
        h.input.onPerformed { _ in await h.show(changed: Harness.small) }
    }

    /// Takeover mode: the app `open` started must be in front before `done` counts.
    @Test func doneIsNotAcceptedWhileTheOpenedAppIsNotInFront() async throws {
        let notes = AppRef(name: "Notes", bundleID: "com.apple.Notes", pid: 300)
        let h = try await Harness(
            [
                .lines("open \"Notes\""), .lines("done \"opened\""),
                FakeReply([.delay(1), .text("done \"opened\"\n")]),
            ], judge: EngineJudge())
        h.probe.set { $0.openApps["Notes"] = notes }
        Self.reacting(h)
        await h.show()
        await h.start("open Notes", mode: .takeover)
        #expect(await h.drive { h.fake.requests.count == 3 })
        #expect(h.context(2).contains("\"Notes\" is not in front"))
        h.probe.set { $0.front = notes }
        let end = await h.finish()
        #expect(end?.outcome.state == .done)
    }

    @Test func aLowCompletionScoreKeepsTheTaskGoing() async throws {
        let judge = EngineJudge(done: 0.3)
        let h = try await Harness(
            [
                .lines("scroll 640 400 0 3"), .lines("done \"scrolled\""),
                FakeReply([.delay(1), .text("done \"scrolled\"\n")]),
            ], judge: judge)
        Self.reacting(h)
        await h.show()
        await h.start("scroll down")
        #expect(await h.drive { h.fake.requests.count == 3 })
        #expect(h.context(2).contains("not done yet"))
        judge.state.withLock { $0.done = 0.9 }
        let end = await h.finish()
        #expect(end?.outcome.state == .done)
        #expect(judge.doneQuestions == 2)
    }

    @Test(arguments: [true, false])
    func noVerdictMeansUnverifiedAndNothingIsRedone(timeout: Bool) async throws {
        let judge = EngineJudge(done: timeout ? 0.9 : nil)
        if timeout { judge.state.withLock { $0.doneDelay = 5.5 } }  // past the 5 s limit
        let h = try await Harness([.lines("scroll 640 400 0 3"), .lines("done \"scrolled\"")], judge: judge)
        Self.reacting(h)
        await h.show()
        await h.start("scroll down")
        let end = await h.finish()
        #expect(end?.outcome.state == .unverified)
        #expect(h.recording.performedLines == ["scroll 640 400 0 3"])
        #expect(h.fake.requests.count == 2)
    }

    // MARK: single-model mode

    @Test(arguments: [true, false])
    func withoutAJudgeDoneIsTrustedOnlyInSingleModelMode(single: Bool) async throws {
        let h = try await Harness([.lines("scroll 640 400 0 3"), .lines("done \"scrolled\"")], trustsDone: single)
        Self.reacting(h)
        await h.show()
        await h.start("scroll down")
        let end = await h.finish()
        #expect(end?.outcome.state == (single ? .done : .unverified))
        #expect(h.recording.performedLines == ["scroll 640 400 0 3"])
        #expect(h.fake.requests.count == 2)
    }

    @Test func singleModelModeStillWantsAScreenChangeBeforeDone() async throws {
        // The last action changed nothing: `done` is not taken, the model is told.
        let h = try await Harness(
            [.lines("click 100 100", "done \"clicked\""), .lines("done \"nothing to do\"")], trustsDone: true)
        await h.show()
        await h.start("click it")
        #expect(await h.drive { h.fake.requests.count == 2 })
        #expect(h.context(1).contains("changed nothing on screen"), "\(h.context(1))")
        _ = await h.finish()
    }

    @Test func aCompletionCheckWithinFiveSecondsCounts() async throws {
        let judge = EngineJudge(done: 0.9)
        judge.state.withLock { $0.doneDelay = 4.5 }
        let h = try await Harness([.lines("scroll 640 400 0 3"), .lines("done \"scrolled\"")], judge: judge)
        Self.reacting(h)
        await h.show()
        await h.start("scroll down")
        let end = await h.finish()
        #expect(end?.outcome.state == .done)
    }

    @Test func aReadOnlyTaskIsDoneWithoutACheck() async throws {
        let judge = EngineJudge(done: 0.1)
        let h = try await Harness([.lines("done \"The page is about pricing.\"")], judge: judge)
        await h.show()
        await h.start("what is this page about")
        let end = await h.finish()
        #expect(end?.outcome.state == .done)
        #expect(end?.outcome.summary == "The page is about pricing.")
        #expect(judge.doneQuestions == 0)
        #expect(h.recording.calls.isEmpty)
    }

    /// The judge timeouts and thresholds the loop and the gate start from.
    @Test func judgeLimitsStartAtTheDocumentedValues() {
        let limits = EngineLimits()
        #expect(limits.doneJudgeTimeout == 5 && limits.doneThreshold == 0.5)
        #expect(limits.planJudgeTimeout == 2 && limits.planThreshold == 0.5)
        #expect(limits.earlyDoneThreshold == 0.8 && limits.earlyDoneMaxLatency == 1)
        let safety = SafetySettings()
        #expect(safety.judgeTimeout == 2.5 && safety.threshold == 0.6 && safety.confirmTimeout == 30)
    }
}
