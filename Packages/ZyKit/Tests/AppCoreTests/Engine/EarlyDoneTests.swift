import Foundation
import Synchronization
import TestSupport
import Testing

@testable import AppCore

/// After a round that acted without `done`, the next round's planning runs
/// beside a completion check; a quick, confident check ends the task.
@Suite struct EarlyDoneTests {
    static func reacting(_ h: Harness) {
        h.input.onPerformed { _ in await h.show(changed: Harness.small) }
    }

    @Test func aQuickConfidentCheckEndsTheTaskBeforeTheNextAction() async throws {
        let h = try await Harness(
            [.lines("click 100 200"), FakeReply([.delay(3), .text("click 300 300\n")])], judge: EngineJudge(done: 0.9),
            earlyDone: true)
        Self.reacting(h)
        await h.show()
        await h.start("press the button")
        let end = await h.finish()
        #expect(end?.outcome.state == .done)
        #expect(end?.reason == .done)
        #expect(h.recording.performedLines == ["click 100 200"])
        #expect(h.fake.requests.count == 2)
        #expect(await realTimeUntil { h.fake.counts.cancelled == 1 })
    }

    @Test func aLowScoreLetsTheRoundGoOn() async throws {
        let h = try await Harness(
            [.lines("click 100 200"), FakeReply([.delay(3), .text("click 300 300\n")]), .lines("done \"pressed\"")],
            judge: EngineJudge(done: 0.6), earlyDone: true)
        Self.reacting(h)
        await h.show()
        await h.start("press both buttons")
        let end = await h.finish()
        #expect(h.recording.performedLines == ["click 100 200", "click 300 300"])
        #expect(end?.outcome.state == .done)
        #expect(end?.outcome.summary == "pressed")
    }

    @Test func aSlowJudgeIsNotUsedForIt() async throws {
        let judge = EngineJudge(done: 0.95)
        judge.state.withLock { $0.doneDelay = 1.5 }
        let h = try await Harness(
            [
                .lines("click 100 200"), FakeReply([.delay(3), .text("click 300 300\n")]),
                FakeReply([.delay(3), .text("click 500 500\n")]), .lines("done \"pressed\""),
            ], judge: judge, earlyDone: true)
        Self.reacting(h)
        await h.show()
        await h.start("press three buttons")
        let end = await h.finish()
        #expect(h.recording.performedLines == ["click 100 200", "click 300 300", "click 500 500"])
        // Round 2 timed the judge (too slow, ignored); round 3 did not ask;
        // the final check after `done` did.
        #expect(judge.doneQuestions == 2)
        #expect(end?.outcome.state == .done)
    }

    @Test func plannedStepsNotMarkedFinishedWaitForTheModel() async throws {
        let h = try await Harness(
            [
                .lines("plan \"Open the page\" \"Read the price\"", "click 100 200"),
                FakeReply([
                    .delay(3), .text("task done 1\ntask done 2\nsay \"It costs 5 euros\"\ndone \"read the price\"\n"),
                ]),
            ], judge: EngineJudge(done: 0.95), earlyDone: true)
        Self.reacting(h)
        await h.show()
        await h.start("what does it cost")
        let end = await h.finish()
        #expect(h.log.said == ["It costs 5 euros"])
        #expect(end?.outcome.summary == "read the price")
        #expect(end?.stepsDone == 2)
    }

    @Test func dryRunsNeverCheckEarly() async throws {
        let judge = EngineJudge(done: 0.95)
        let h = try await Harness([.lines("click 100 200", "done \"clicked\"")], judge: judge, earlyDone: true)
        await h.show()
        await h.start("click it", mode: .dryRun)
        _ = await h.finish()
        #expect(judge.doneQuestions == 0)
        #expect(h.recording.calls.isEmpty)
    }
}

@Suite struct AppExpectationTests {
    static func app(_ name: String, _ bundle: String? = nil, pid: Int32 = 1) -> AppRef {
        AppRef(name: name, bundleID: bundle, pid: pid)
    }

    @Test func namesMatchWholeWords() {
        #expect(AppExpectation(name: "Chrome").matches(Self.app("Google Chrome")))
        #expect(AppExpectation(name: "Google Chrome.app").matches(Self.app("Google Chrome")))
        #expect(AppExpectation(name: "Visual Studio Code").matches(Self.app("Code")))
        #expect(!AppExpectation(name: "Mail").matches(Self.app("Mailspring")))
        #expect(!AppExpectation(name: "Notes").matches(Self.app("Stickies")))
    }

    @Test func onlyAFolderPathCountsAsFinder() {
        #expect(AppExpectation(name: "~/Documents").matches(Self.app("Finder")))
        #expect(AppExpectation(name: "/Applications").matches(Self.app("Finder")))
        // Finder in front means the app did not come forward.
        #expect(!AppExpectation(name: "Notes").matches(Self.app("Finder")))
        #expect(!AppExpectation(name: "Google Chrome").matches(Self.app("Finder")))
    }

    @Test func pidAndBundleIDDecideBeforeTheName() {
        let notes = AppExpectation(name: "Notes", bundleID: "com.apple.Notes", pid: 200)
        #expect(notes.matches(Self.app("Something", nil, pid: 200)))
        #expect(notes.matches(Self.app("Notizen", "com.apple.notes", pid: 5)))
        #expect(!notes.matches(Self.app("Notes", "com.example.notes", pid: 5)))
    }
}
