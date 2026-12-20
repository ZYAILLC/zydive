import Foundation
import Synchronization
import TestSupport
import Testing

@testable import AppCore

/// The twelve loop behaviours every build must keep, with a scripted model,
/// a fake screen, recording input and a manual clock. Nothing here touches
/// the real screen, mouse or keyboard.
@Suite struct TaskLoopTests {
    // 1
    @Test func aReplyCutAnywhereRunsEachLineOnce() async throws {
        let text = "click 100 200\nscroll 640 400 0 3\npress cmd+a\ndone \"tidied\"\n"
        let expected = ["click 100 200", "scroll 640 400 0 3", "press cmd+a"]
        for (cut, reply) in FakeReply.everyCut(of: text).enumerated() {
            let h = try await Harness([reply])
            h.input.onPerformed { _ in await h.show(changed: Harness.small) }
            await h.show()
            await h.start("tidy the page")
            let end = await h.finish()
            #expect(h.recording.performedLines == expected)
            #expect(end?.reason == .unverified, "cut \(cut + 1): \(String(describing: end)) \(h.contexts)")
            #expect(h.fake.counts.started == 1)
        }
    }

    // 2
    @Test func aReplyResentAfterAReconnectRunsEachLineOnce() async throws {
        let text = "click 100 200\ntype \"abc\"\ndone \"typed\"\n"
        let scalars = Array(text.unicodeScalars)
        func piece(_ a: Int, _ b: Int, attempt: Int) -> StreamDelta {
            StreamDelta(String(String.UnicodeScalarView(scalars[a..<b])), offset: a, attempt: attempt)
        }
        // First attempt: the first line and part of the second, one piece
        // twice; then the connection restarts and the reply comes again.
        let deltas = [
            piece(0, 6, attempt: 0), piece(0, 6, attempt: 0), piece(6, 14, attempt: 0), piece(14, 18, attempt: 0),
            piece(0, 14, attempt: 1), piece(14, 20, attempt: 1), piece(14, 20, attempt: 1),
            piece(20, scalars.count, attempt: 1),
        ]
        let h = try await Harness(planner: { _ in ResendingPlanner([deltas]) })
        h.input.onPerformed { _ in await h.show(changed: Harness.small) }
        await h.show()
        await h.start("type abc")
        _ = await h.finish()
        #expect(h.recording.performedLines == ["click 100 200", "type \"abc\""])
    }

    // 3
    @Test func linesAfterAConfirmationWaitAndAllGoWhenTheUserDeclines() async throws {
        let users = ScriptedUsers(.hold)
        let h = try await Harness(
            [.lines("press #1", "type \"later\"", "click 300 300")], users: users)
        await h.show(elements: [el(1, "AXButton", title: "Send"), el(2, "AXTextField", title: "Message")])
        await h.start("reply to Ann")
        #expect(await h.drive { await h.state() == .confirming })
        // While the island asks, the later lines wait: nothing reached the app.
        await h.clock.advance(by: 5, step: 0.05)
        #expect(h.recording.calls.isEmpty)
        #expect(users.confirms.count == 1)
        users.answer(.refuse)
        let end = await h.finish()
        #expect(end?.outcome.state == .stopped)
        #expect(end?.reason == .declined)
        #expect(end?.outcome.failure == .refused)
        #expect(h.recording.calls.isEmpty)
        #expect(h.fake.requests.count == 1)
    }

    // 4
    @Test func anUnansweredConfirmationPausesAndContinuingLooksAgain() async throws {
        let users = ScriptedUsers(.hold)
        let h = try await Harness([.lines("press #1"), .lines("done \"nothing sent\"")], users: users)
        let first = await h.show(elements: [el(1, "AXButton", title: "Send")])
        await h.start("reply to Ann")
        #expect(await h.drive { await h.state() == .confirming })
        await h.clock.advance(by: 29, step: 0.5)
        #expect(await h.state() == .confirming)
        await h.clock.advance(by: 1.5, step: 0.05)
        #expect(await h.drive(upTo: 1) { await h.state() == .paused })
        #expect(h.recording.calls.isEmpty)
        // Paused: no new request while the user is away.
        await h.clock.advance(by: 60, step: 1)
        #expect(h.fake.requests.count == 1)

        await h.engine.resume()
        let fresh = await h.show(changed: Harness.small)
        let end = await h.finish()
        #expect(end?.outcome.state == .done)
        #expect(h.fake.requests.count == 2)
        #expect(h.frameSeq(1) == fresh.seq)
        #expect(fresh.seq > first.seq)
        #expect(h.context(1).contains("got no answer"))
        #expect(h.recording.calls.isEmpty)
    }

    // 5
    @Test func stoppingMidActionEndsInputAndEventsAtOnce() async throws {
        let h = try await Harness(
            [.lines("click 100 100", "click 200 200", "click 300 300")], inputDuration: 1.0)
        await h.show()
        await h.start("click three things")
        #expect(await h.drive(step: 0.01) { h.recording.inFlightCount == 1 })
        let stopAt = h.clock.now()
        await h.engine.stop()
        let afterStop = h.clock.now()
        // Nothing new may start after the stop, however long we wait.
        await h.clock.advance(by: 10, step: 0.05)
        #expect(afterStop - stopAt <= 0.05)
        #expect(h.recording.calls.allSatisfy { $0.at <= stopAt + 0.05 })
        #expect(h.recording.performed.isEmpty)  // the click in flight ended as cancelled
        #expect(h.recording.calls.count == 1)
        #expect(h.recording.releaseAllCount >= 1)
        let finished = h.log.finished
        #expect(finished.count == 1)
        #expect(finished.first?.outcome.state == .stopped)
        #expect((finished.first?.at ?? .infinity) <= stopAt + 0.05)
        // The finish is the last event.
        if case .finished? = h.log.all.last?.event {} else { Issue.record("the last event is not the finish") }
    }

    // 6
    @Test func anElementThatMovedIsStaleAndTheOldPlaceIsNotClicked() async throws {
        let h = try await Harness([.lines("press #2"), .lines("done \"looked\"")])
        let save = el(2, "AXButton", title: "Save", x: 400, y: 300)
        await h.show(elements: [save])
        h.probe.set {
            $0.webArea = [2: false]
            $0.rereads[2] = .found(el(2, "AXButton", title: "Save", x: 400, y: 360))
        }
        await h.start("save the file")
        _ = await h.finish()
        #expect(h.recording.calls.isEmpty)
        #expect(h.fake.requests.count == 2)
        #expect(h.context(1).contains("stale_target"))
    }

    // 7
    @Test func theThirdIdenticalRoundIsSkippedAndTheTaskStops() async throws {
        let h = try await Harness([.lines("click 100 200"), .lines("click 100 200"), .lines("click 100 200")])
        await h.show()
        await h.start("press the button")
        let end = await h.finish()
        #expect(h.recording.performedLines == ["click 100 200", "click 100 200"])
        #expect(end?.reason == .repeating)
        #expect(end?.outcome.state == .failed)
        #expect(h.fake.requests.count == 3)
        #expect(h.context(2).contains("exactly the same actions"))
    }

    // 8
    @Test func doneAfterAnActionThatChangedNothingIsNotDone() async throws {
        let judge = EngineJudge(done: 0.95)
        let h = try await Harness([.lines("click 100 200", "done \"saved\""), .lines("done \"saved\"")], judge: judge)
        await h.show()
        await h.start("save it")
        let end = await h.finish()
        #expect(h.fake.requests.count == 2)
        #expect(h.context(1).contains("changed nothing on screen"))
        // The first done was refused before the judge was asked.
        #expect(judge.doneQuestions == 1)
        #expect(end?.outcome.state == .done)
    }

    /// A browser can load a new page without the capture reporting changed
    /// pixels in time. Other elements than the round was planned on count
    /// as the screen reacting: the model is not told its click did nothing.
    @Test func newElementsCountAsAReactionWhenNoFrameShowsAChange() async throws {
        let button = UIElementInfo(id: 1, role: "AXButton", title: "Search", rect: PixelRect(x: 80, y: 190, width: 40, height: 20))
        for pageChanges in [true, false] {
            let h = try await Harness([.lines("click 100 200"), .lines("done \"searched\"")])
            await h.show(elements: [button])
            if pageChanges {
                let feed = h.elements
                let (w, height) = (h.screen.width, h.screen.height)
                await feed.setReread { frame in
                    await feed.put(
                        ElementTable(id: "results", frameSeq: frame.seq, items: [:], truncated: false, width: w, height: height))
                }
            }
            await h.start("search")
            _ = await h.finish()
            #expect(h.fake.requests.count == 2)
            #expect(h.context(1).contains("No visible screen change") == !pageChanges)
        }
    }

    // 9
    @Test func nothingIsRequestedWhileCaptureIsHeld() async throws {
        let h = try await Harness([.lines("done \"read it\"")])
        await h.show()
        h.screen.hold(.cannotMask)
        #expect(await h.drive(upTo: 1) { await h.frames.isHeld })
        await h.start("what does this page say")
        await h.clock.advance(by: 20, step: 0.1)
        #expect(h.fake.counts.started == 0)
        #expect(h.log.notices.contains(.captureHeld(.cannotMask)))
        // Held past 30 s: the task pauses; still no request.
        await h.clock.advance(by: 11, step: 0.1)
        #expect(await h.state() == .paused)
        #expect(h.fake.counts.started == 0)

        h.screen.resume()
        await h.show(changed: Harness.small)
        await h.engine.resume()
        let end = await h.finish()
        #expect(h.fake.counts.started == 1)
        #expect(end?.outcome.state == .done)
    }

    // 10
    @Test(arguments: [RunMode.guide, RunMode.dryRun])
    func explainAndDryRunNeverCallTheInputBackend(mode: RunMode) async throws {
        let reply = FakeReply.lines(
            "say \"here is how\"", "click 100 200", "type \"hello\"", "open \"Notes\"", "press #1", "press cmd+q",
            "point 300 300 \"here\"", "done \"shown\"")
        let h = try await Harness([reply, reply])
        await h.show(elements: [el(1, "AXButton", title: "Send")])
        await h.start("show me around", mode: mode)
        let end = await h.finish()
        #expect(h.recording.calls.isEmpty)
        #expect(h.recording.releaseAllCount == 0)
        #expect(await h.runner.sentCount == 0)
        #expect(h.fake.requests.count == 1)  // one round only
        #expect(end?.outcome.state == .done)
        if mode == .dryRun {
            let plan = await h.engine.plannedSteps
            #expect(plan.map(\.text) == ["click 100 200", "type", "open \"Notes\"", "press #1", "press cmd+q"])
            #expect(plan.first { $0.text == "press #1" }?.asksFirst == true)
            #expect(plan.first { $0.text == "press cmd+q" }?.asksFirst == true)
            #expect(plan.first { $0.text == "click 100 200" }?.asksFirst == false)
            #expect(h.log.steps.contains { $0.status == .confirming })
        } else {
            #expect(end?.reason == .answered)
            #expect(h.log.said == ["here is how"])
        }
    }

    // 11
    @Test func noKeysGoOutWhenTheOpenedAppIsNotInFront() async throws {
        let notes = AppRef(name: "Notes", bundleID: "com.apple.Notes", pid: 200)
        let h = try await Harness(
            [.lines("open \"Notes\"", "type \"hello\""), .lines("type \"hello\""), .lines("done \"typed\"")])
        h.probe.set {
            $0.openApps["Notes"] = notes
            $0.activateWorks = false  // Notes never comes forward
        }
        h.input.onPerformed { _ in await h.show(changed: PixelRect(x: 0, y: 0, width: 1280, height: 800)) }
        await h.show()
        await h.start("write hello in Notes", mode: .takeover)
        let end = await h.finish()
        #expect(h.recording.performedLines == ["open \"Notes\""])
        #expect(h.probe.activations.contains("Notes"))
        #expect(h.fake.requests.count >= 3)
        #expect(h.context(2).contains("target_not_frontmost"))
        // done is not accepted while Notes is not in front.
        #expect(end?.outcome.state != .done)
    }

    // 12
    @Test func somethingSaidMidTaskInterruptsTheRound() async throws {
        let h = try await Harness(
            [FakeReply([.text("click 100 200\n"), .stall]), .lines("done \"checked\"")], judge: EngineJudge())
        h.input.onPerformed { _ in await h.show(changed: Harness.small) }
        await h.show()
        await h.start("open the pricing page")
        #expect(await h.drive { h.recording.performed.count == 1 })
        await h.engine.say("also check the yearly price")
        let end = await h.finish()
        #expect(await realTimeUntil { h.fake.counts.cancelled == 1 })
        #expect(h.fake.requests.count == 2)
        let context = h.context(1)
        #expect(context.contains("also check the yearly price"))
        #expect(context.contains("The user added to the task"))
        #expect(end?.outcome.state == .done)
    }

    @Test func aStopWordStopsTheTask() async throws {
        let h = try await Harness([FakeReply([.text("click 100 200\n"), .stall])])
        await h.show()
        await h.start("open the pricing page")
        #expect(await h.drive { h.recording.performed.count == 1 })
        await h.engine.say("停")
        let end = await h.finish(upTo: 1)
        #expect(end?.reason == .stopped)
        #expect(end?.outcome.state == .stopped)
    }
}

@Suite struct StopSwitchHookTests {
    @Test func escTwiceStopsTheTaskAndLetsGoOfEverything() async throws {
        let clock = TestClock()
        let stopSwitch = StopSwitch()
        let screen = FakeScreen(clock: clock)
        let frames = FrameStore(clock: clock)
        let input = RecordingInput(clock: clock, duration: 1)
        let planner = FakePlanner([.lines("click 100 100", "click 200 200")], clock: clock)
        let users = ScriptedUsers()
        let runner = CommandRunner(
            gate: SafetyGate(judge: nil, clock: clock), input: input, userGate: users, clock: clock, frames: frames,
            stopSwitch: stopSwitch)
        let engine = TaskEngine(
            EngineDependencies(
                planner: planner, judge: nil, runner: runner, userGate: users, frames: frames, clock: clock,
                stopSwitch: stopSwitch))
        await engine.attachStopSwitch()
        try await screen.start(.display(id: nil))
        await frames.ingest(.frame(screen.sendFrame(frontApp: Harness.finder)!))
        await engine.start(TaskRequest("click twice", mode: .takeover))
        #expect(await input.waitForCalls(0))
        for _ in 0..<100_000 where input.inFlightCount == 0 { await Task.yield() }
        #expect(input.inFlightCount == 1)
        await stopSwitch.stop(.doubleEscape)
        await clock.advance(by: 5, step: 0.1)
        #expect(await engine.lastEnd?.reason == .stopped)
        #expect(input.performed.isEmpty)
        #expect(input.calls.count == 1)
        #expect(input.releaseAllCount >= 1)
        // A new task from the user arms the switch again.
        #expect(stopSwitch.isStopped)
    }
}
