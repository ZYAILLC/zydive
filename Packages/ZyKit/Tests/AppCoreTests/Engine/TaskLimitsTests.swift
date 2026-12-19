import Foundation
import Synchronization
import TestSupport
import Testing

@testable import AppCore

/// Limits, failures and what the loop does after each.
@Suite struct TaskLimitsTests {
    /// The screen shows a small change after every action.
    static func reacting(_ h: Harness) {
        h.input.onPerformed { _ in await h.show(changed: Harness.small) }
    }

    @Test func theRoundLimitStopsAndContinuingCountsAgain() async throws {
        var limits = EngineLimits()
        limits.maxRounds = 3
        let replies = (1...5).map { FakeReply.lines("scroll 640 400 0 \($0)") } + [.lines("done \"scrolled\"")]
        let h = try await Harness(replies, judge: EngineJudge(), limits: limits)
        Self.reacting(h)
        await h.show()
        await h.start("scroll down")
        let end = await h.finish()
        #expect(end?.reason == .roundLimit)
        #expect(end?.reason.canContinue == true)
        #expect(end?.outcome.state == .failed)
        #expect(h.fake.requests.count == 3)

        await h.engine.resume()
        let again = await h.finish()
        #expect(again?.outcome.state == .done)
        #expect(h.fake.requests.count == 6)
    }

    /// The finished event of a limit stop says why and how far the task
    /// got, so the island can offer Continue; Esc twice after the stop (to
    /// end the reading of a message, say) does not stop the continued task.
    @Test func aLimitStopSaysItCanContinueAndHowFarItGot() async throws {
        var limits = EngineLimits()
        limits.maxRounds = 2
        let replies = (1...3).map { FakeReply.lines("scroll 640 400 0 \($0)") } + [.lines("done \"scrolled\"")]
        let stop = StopSwitch()
        let h = try await Harness(replies, judge: EngineJudge(), limits: limits, stopSwitch: stop)
        await h.engine.attachStopSwitch()
        Self.reacting(h)
        await h.show()
        await h.start("scroll down")
        let end = await h.finish()
        #expect(end?.reason == .roundLimit)
        #expect(await h.drive { h.log.finished.count == 1 })
        let outcome = try #require(h.log.finished.last?.outcome)
        #expect(outcome.state == .failed)
        #expect(outcome.reason == .roundLimit)
        #expect(outcome.canContinue)
        #expect(outcome.actionsDone == 2)

        #expect(await stop.stop(.doubleEscape))
        await h.engine.resume()
        let again = await h.finish()
        #expect(again?.outcome.state == .done, "\(String(describing: again?.reason))")
        #expect(h.fake.requests.count == 4)
        #expect(await h.drive { h.log.finished.count == 2 })
        #expect(h.log.finished.last?.outcome.canContinue == false)
    }

    /// Ends that are not limits are not offered Continue.
    @Test func otherEndsCannotContinue() async throws {
        let h = try await Harness([FakeReply([.fail(QuotaError())])])
        await h.show()
        await h.start("anything")
        _ = await h.finish()
        #expect(await h.drive { h.log.finished.count == 1 })
        let outcome = try #require(h.log.finished.last?.outcome)
        #expect(outcome.reason == .quota)
        #expect(!outcome.canContinue)
    }

    @Test func waitingForTheUserDoesNotCountAsWorkingTime() async throws {
        var limits = EngineLimits()
        limits.maxActiveSeconds = 10
        let users = ScriptedUsers(.hold)
        let h = try await Harness(
            [.lines("press #1"), .lines("done \"sent\"")], judge: EngineJudge(), users: users, limits: limits)
        Self.reacting(h)
        await h.show(elements: [el(1, "AXButton", title: "Send")])
        await h.start("send it")
        #expect(await h.drive { await h.state() == .confirming })
        await h.clock.advance(by: 20, step: 0.5)
        users.answer(.allow)
        let end = await h.finish()
        let waits = await h.engine.timings.map(\.userWait)
        #expect(end?.outcome.state == .done, "\(String(describing: end?.reason)) \(waits) \(h.clock.now())")
    }

    @Test func theTimeLimitStopsTheTask() async throws {
        var limits = EngineLimits()
        limits.maxActiveSeconds = 10
        let replies = (1...10).map { FakeReply.lines("wait 4000", "scroll 640 400 0 \($0)") }
        let h = try await Harness(replies, limits: limits)
        Self.reacting(h)
        await h.show()
        await h.start("scroll slowly")
        let end = await h.finish()
        #expect(end?.reason == .timeLimit)
        #expect(h.fake.requests.count == 3)
    }

    @Test func threeRoundsWithoutProgressStop() async throws {
        let replies = (1...5).map { FakeReply.lines("scroll 640 400 0 \($0)") }
        let h = try await Harness(replies)
        await h.show()
        await h.start("find the footer")
        let end = await h.finish()
        #expect(end?.reason == .noProgress)
        #expect(h.fake.requests.count == 3)
    }

    @Test func aUsageLimitStopsAtOnceWithoutAnotherModel() async throws {
        let h = try await Harness([FakeReply([.fail(QuotaError())]), .lines("done \"never\"")])
        await h.show()
        await h.start("anything")
        let end = await h.finish()
        #expect(end?.reason == .quota)
        #expect(h.fake.requests.count == 1)
        #expect(h.log.notices.contains(.quotaExhausted(vendor: "fake")))
    }

    @Test func aSignInProblemStopsAtOnceAndSaysWhichModel() async throws {
        let h = try await Harness([FakeReply([.fail(SignInError())]), .lines("done \"never\"")])
        await h.show()
        await h.start("anything")
        let end = await h.finish()
        #expect(end?.reason == .modelFailed)
        #expect(h.fake.requests.count == 1)
        #expect(h.log.notices.contains(.modelFailed(vendor: "fake", .fatal)))
    }

    @Test func aDroppedConnectionIsRetriedOnceWhenNothingRan() async throws {
        let h = try await Harness([.disconnect(after: 5, of: "click 100 200\n"), .lines("done \"looked\"")])
        await h.show()
        await h.start("look around")
        let end = await h.finish()
        #expect(end?.outcome.state == .done)
        #expect(h.fake.requests.count == 2)
        #expect(h.recording.calls.isEmpty)
        // A plain retry: the same frame, no feedback about a drop.
        #expect(h.frameSeq(1) == h.frameSeq(0))
        #expect(!h.context(1).contains("dropped"))
    }

    @Test func aDropAfterSomethingRanPlansAgainInsteadOfRetrying() async throws {
        let h = try await Harness(
            [FakeReply([.text("click 100 200\n"), .fail(FakePlannerError.disconnected)]), .lines("done \"clicked\"")],
            judge: EngineJudge())
        Self.reacting(h)
        await h.show()
        await h.start("click it")
        let end = await h.finish()
        #expect(h.recording.performedLines == ["click 100 200"])
        #expect(h.fake.requests.count == 2)
        #expect(h.context(1).contains("The connection to you dropped"))
        #expect(h.context(1).contains("click 100 200: ok"))
        #expect(end?.outcome.state == .done)
    }

    @Test func twoFailedRequestsInARowStop() async throws {
        let h = try await Harness([.disconnect(after: 3, of: "click 1 1\n"), .disconnect(after: 3, of: "click 1 1\n")])
        await h.show()
        await h.start("anything")
        let end = await h.finish()
        #expect(end?.reason == .modelFailed)
        #expect(h.fake.requests.count == 2)
    }

    @Test func aSilentModelIsCutAfterTheFirstTokenTimeout() async throws {
        let h = try await Harness([FakeReply([.delay(25), .text("click 100 200\n")]), .lines("done \"ok\"")])
        await h.show()
        await h.start("anything")
        #expect(await h.drive(upTo: 19.9) { h.fake.counts.started == 2 } == false)
        let end = await h.finish()
        // The stream's end handler runs on its own after the cut.
        #expect(await realTimeUntil { h.fake.counts.cancelled == 1 })
        #expect(h.fake.requests.count == 2)
        #expect(h.recording.calls.isEmpty)
        #expect(end?.outcome.state == .done)
    }

    @Test func aHardRuleRefusingTwiceStops() async throws {
        let h = try await Harness([.lines("press cmd+control+q"), .lines("press cmd+control+q")])
        await h.show()
        await h.start("lock the screen")
        let end = await h.finish()
        #expect(end?.reason == .hardDenied)
        #expect(h.fake.requests.count == 2)
        #expect(h.context(1).contains("refused by a safety rule"))
        #expect(h.recording.calls.isEmpty)
    }

    @Test func threeFailedActionsInARowStop() async throws {
        let h = try await Harness((1...4).map { FakeReply.lines("scroll 640 400 0 \($0)") })
        for _ in 0..<3 { h.recording.enqueue(.failure(.eventFailed, detail: "could not post")) }
        await h.show()
        await h.start("scroll")
        let end = await h.finish()
        #expect(end?.reason == .failures)
        #expect(end?.outcome.failure == .eventFailed)
        #expect(h.fake.requests.count == 3)
    }

    @Test func aFailedLineDropsTheRestOfTheRound() async throws {
        let h = try await Harness([.lines("scroll 640 400 0 1", "scroll 640 400 0 2"), .lines("done \"ok\"")])
        h.recording.enqueue(.failure(.eventFailed, detail: "could not post"))
        await h.show()
        await h.start("scroll")
        _ = await h.finish()
        #expect(h.recording.calls.count == 1)
        #expect(h.context(1).contains("event_failed"))
    }

    @Test func atMostSixScreenChangingLinesRunPerRound() async throws {
        let lines = (1...8).map { "scroll 640 400 0 \($0)" }
        let h = try await Harness(
            [FakeReply([.text(lines.joined(separator: "\n") + "\n")]), .lines("done \"ok\"")], judge: EngineJudge())
        Self.reacting(h)
        await h.show()
        await h.start("scroll a lot")
        _ = await h.finish()
        #expect(h.recording.performedLines == Array(lines.prefix(6)))
        #expect(h.context(1).contains("Only 6 screen-changing commands"))
    }

    @Test func theReplyIsCutAfterTwelveValidLines() async throws {
        let lines = (1...15).map { "move \($0 * 10) 100" }
        // The model keeps writing: only cutting the request ends it.
        var reply = FakeReply.text(lines.joined(separator: "\n") + "\n", chunkSize: 12)
        reply.steps.append(.stall)
        let h = try await Harness([reply, .lines("done \"ok\"")])
        await h.show()
        await h.start("wiggle")
        _ = await h.finish()
        #expect(h.recording.performedLines == Array(lines.prefix(12)))
        // The stream's end handler runs on its own after the cut.
        #expect(await realTimeUntil { h.fake.counts.cancelled == 1 })
    }

    @Test func theReplyIsCutAtDone() async throws {
        var reply = FakeReply.text("scroll 640 400 0 3\ndone \"ok\"\nclick 100 200\nclick 300 300\n", chunkSize: 6)
        reply.steps.append(.stall)
        let h = try await Harness([reply], judge: EngineJudge())
        Self.reacting(h)
        await h.show()
        await h.start("scroll")
        let end = await h.finish()
        #expect(h.recording.performedLines == ["scroll 640 400 0 3"])
        // The stream's end handler runs on its own after the cut.
        #expect(await realTimeUntil { h.fake.counts.cancelled == 1 })
        #expect(end?.outcome.state == .done)
    }

    @Test func aBigChangeEndsTheRoundsClicksAndKeys() async throws {
        let h = try await Harness(
            [.lines("open \"Notes\"", "click 100 200", "type \"x\"", "note \"opened\""), .lines("done \"ok\"")],
            judge: EngineJudge())
        Self.reacting(h)
        await h.show()
        await h.start("open Notes")
        _ = await h.finish()
        #expect(h.recording.performedLines == ["open \"Notes\""])
        #expect(h.context(1).contains("changed a lot"))
        #expect(h.context(1).contains("opened"))  // the note still counted
    }

    @Test(arguments: [nil, 0.9] as [Double?])
    func anUnexpectedChangeWhileTheModelWritesPlansAgainUnlessTheJudgeSaysItHolds(planScore: Double?) async throws {
        let judge = EngineJudge()
        judge.state.withLock { $0.plan = planScore }
        let h = try await Harness(
            [
                FakeReply([.text("scroll 640 400 0 3\n"), .delay(3), .text("click 100 200\n")]),
                .lines("done \"ok\""),
            ], judge: judge)
        await h.show()
        await h.start("scroll then click")
        #expect(await h.drive { h.recording.performed.count == 1 })
        await h.clock.advance(by: 1.5, step: 0.05)
        await h.show(changed: PixelRect(x: 300, y: 200, width: 400, height: 300), windows: 2)  // a new window
        _ = await h.finish()
        if planScore == nil {
            #expect(h.recording.performedLines == ["scroll 640 400 0 3"])
            #expect(h.context(1).contains("changed while you were writing"))
        } else {
            #expect(h.recording.performedLines == ["scroll 640 400 0 3", "click 100 200"])
        }
    }

    @Test func theModelsQuestionIsAnsweredAndAddedToTheTask() async throws {
        let users = ScriptedUsers()
        users.choose(answers: ["The work one"])
        let h = try await Harness(
            [.lines("ask \"Which account?\" \"Home\" \"The work one\"", "click 1 1"), .lines("done \"picked\"")],
            users: users)
        await h.show()
        await h.start("sign in")
        let end = await h.finish()
        #expect(users.questions.first?.options == ["Home", "The work one"])
        #expect(h.recording.calls.isEmpty)  // the line after the question waited for a new plan
        #expect(h.context(1).contains("The work one"))
        #expect(h.log.states.contains(.asking))
        #expect(end?.outcome.state == .done)
    }

    @Test func aRoundThatOnlyTalksWaitsForTheUser() async throws {
        let h = try await Harness([.lines("say \"Which file?\""), .lines("done \"found\"")])
        await h.show()
        await h.start("open the report")
        #expect(await h.drive { await h.state() == .asking })
        await h.clock.advance(by: 120, step: 1)
        #expect(h.fake.requests.count == 1)  // no time limit while asking
        await h.engine.say("the March one")
        let end = await h.finish()
        #expect(h.context(1).contains("the March one"))
        #expect(end?.outcome.state == .done)
    }

    @Test func takingOverPausesAndContinuingLooksAgain() async throws {
        let h = try await Harness(
            [FakeReply([.text("click 100 200\n"), .stall]), .lines("done \"ok\"")], judge: EngineJudge(),
            inputDuration: 0)
        Self.reacting(h)
        await h.show()
        await h.start("click", mode: .takeover)
        #expect(await h.drive { h.recording.performed.count == 1 })
        await h.engine.userTookOver()
        #expect(await h.drive(upTo: 1) { await h.state() == .paused })
        #expect(h.recording.releaseAllCount >= 1)
        await h.engine.resume()
        let fresh = await h.show(changed: Harness.small)
        let end = await h.finish()
        #expect(h.frameSeq(1) == fresh.seq)
        #expect(h.context(1).contains("The user just used the mouse or keyboard"))
        #expect(end?.outcome.state == .done)
    }

    /// A takeover stops the input at once; Continue lets it out again, so
    /// the next round's line is carried out instead of ending as stopped.
    @Test func continuingAfterATakeoverAllowsInputAgain() async throws {
        let h = try await Harness(
            [FakeReply([.text("click 100 200\n"), .stall]), .lines("click 300 300", "done \"ok\"")],
            judge: EngineJudge(), inputDuration: 0)
        Self.reacting(h)
        await h.show()
        await h.start("click", mode: .takeover)
        #expect(await h.drive { h.recording.performed.count == 1 })
        await h.engine.userTookOver()
        #expect(h.recording.isStopped && h.recording.stopCount >= 1)
        #expect(await h.drive(upTo: 1) { await h.state() == .paused })
        await h.engine.resume()
        await h.show(changed: Harness.small)
        let end = await h.finish()
        #expect(!h.recording.isStopped)
        #expect(h.recording.performedLines == ["click 100 200", "click 300 300"])
        #expect(end?.outcome.state == .done)
    }

    @Test func timingsCoverEveryStage() async throws {
        let h = try await Harness([.lines("click 100 200", "done \"ok\"")], judge: EngineJudge())
        Self.reacting(h)
        await h.show()
        await h.start("click")
        _ = await h.finish()
        let t = await h.engine.timings
        #expect(t.count == 1)
        let click = try #require(t.first)
        #expect(click.verb == "click")
        #expect(click.firstTokenAt != nil)
        #expect(click.assessedAt != nil)
        #expect(click.startedAt != nil)
        #expect(click.executedAt != nil)
        #expect(click.requestAt <= click.lineDoneAt)
        let done = h.log.steps.last { $0.status == .done }
        #expect(done?.text == "click 100 200")
        #expect(done?.durationMs != nil)
    }
}
