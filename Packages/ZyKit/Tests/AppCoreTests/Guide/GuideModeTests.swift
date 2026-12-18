import Foundation
import TestSupport
import Testing

@testable import AppCore

/// Guide mode on the real task loop, safety gate and runner, with a fake
/// screen, fake element tables, a scripted model and recording input.
@Suite struct GuideModeTests {
    static let settings = AppRef(name: "System Settings", bundleID: "com.apple.systempreferences", pid: 300)

    /// The Network pane: a sidebar row and the TCP/IP fields.
    static func pane(ip: String? = nil, configure: String = "Using DHCP") -> [UIElementInfo] {
        [
            UIElementInfo(id: 1, role: "AXRow", title: "Network", rect: PixelRect(x: 20, y: 120, width: 200, height: 30)),
            UIElementInfo(
                id: 2, role: "AXPopUpButton", title: "Configure IPv4", value: configure,
                rect: PixelRect(x: 700, y: 300, width: 190, height: 30)),
            UIElementInfo(
                id: 3, role: "AXTextField", title: "IP address", value: ip,
                rect: PixelRect(x: 700, y: 360, width: 190, height: 30)),
        ]
    }

    static let firstStep = FakeReply.lines(
        #"plan "Choose Manually" "Enter a fixed IP address" "Click OK""#,
        #"step 1 #2 "Choose Manually" keep"#,
        #"card 900 300 "Pick Manually in this menu""#)

    func harness(_ replies: [FakeReply], limits: EngineLimits = EngineLimits()) async throws -> Harness {
        let h = try await Harness(replies, limits: limits, front: Self.settings)
        await h.show(front: Self.settings, elements: Self.pane())
        return h
    }

    func requests(_ h: Harness) -> Int { h.fake.requests.count }

    /// Drives the clock until the loop waits for the user.
    func waitsForTheUser(_ h: Harness, upTo seconds: Double = 30) async -> Bool {
        await h.drive(upTo: seconds) { await h.engine.guideWaiting }
    }

    // MARK: never acts

    @Test func aGuideThatTriesToActSendsNoInputAtAll() async throws {
        // The model hears at most the latest few refusals; the parameterized
        // test below covers every acting command.
        let acting = FakeReply.lines(
            #"plan "Open the menu""#, "click 795 315", "press #2", "press cmd+q", #"open "Terminal""#,
            #"type #3 "10.0.0.2""#, #"step 1 #2 "Here" keep"#)
        let h = try await harness([acting, .lines(#"done "shown""#)])
        await h.start("how do I give my Mac a fixed IP address", mode: .guide)
        #expect(await waitsForTheUser(h))
        // The user does the step: the menu now reads Manually.
        await h.show(changed: Harness.small, front: Self.settings, elements: Self.pane(configure: "Manually"))
        let end = await h.finish()
        #expect(end?.outcome.state == .done)
        #expect(end?.reason == .answered)
        #expect(h.recording.calls.isEmpty, "guide mode never reaches the input backend")
        #expect(h.recording.releaseAllCount == 0)
        #expect(await h.runner.sentCount == 0)
        #expect(end?.actions == 0)
        // Every acting line was refused and the model heard why.
        let context = h.context(1)
        for line in ["click 795 315", "press #2", "press cmd+q", "open \"Terminal\""] {
            #expect(context.contains("\(line) is not allowed in guide mode"), "no refusal for \(line)")
        }
        // The drawing went out with where it goes.
        let draws = h.log.all.compactMap { if case .draw(let d) = $0.event { d } else { nil } }
        #expect(draws.contains { $0.line.hasPrefix("step 1 #2") && $0.place?.element == PixelRect(x: 700, y: 300, width: 190, height: 30) })
    }

    @Test(arguments: [
        "click 795 315", "double 10 10", #"type "x""#, "press return", "press #2", "focus #3", #"type #3 "x""#,
        #"open "Notes""#, "drag 1 1 2 2", "scroll 1 1 0 3", "move 5 5", "hold cmd", "hold mouse", "copy 0 0 10 10",
    ])
    func everyActingCommandIsRefusedBeforeTheBackend(_ text: String) async throws {
        let h = try await harness([])
        let table = await h.elements.store.latest
        let frame = try #require(await h.frames.latest)
        let line = try #require(CommandParser.parse(text, width: frame.width, height: frame.height, elements: table)?.parsed)
        let target = TargetProcess(pid: Self.settings.pid, startedAt: .distantPast, bundleID: Self.settings.bundleID)
        let report = await h.runner.run(
            line, context: RunContext(mode: .guide, target: target, app: Self.settings, frame: frame, table: table))
        #expect(!report.result.ok)
        #expect(report.step == .mode)
        #expect(report.decision == .deny(.modeForbidsActions))
        #expect(!report.sent)
        #expect(h.recording.calls.isEmpty)
        // And no permit can be issued for it in guide mode.
        #expect(ExecutionPermit(line: line, target: target, mode: .guide, origin: .user) == nil)
    }

    // MARK: one step at a time

    @Test func theNextStepComesWhenTheScreenChanges() async throws {
        let h = try await harness([
            Self.firstStep,
            .lines("task done 1", #"step 2 #3 "Type the address" keep"#, #"card 900 360 "192.168.1.40""#),
            .lines("task done 2", #"done "Your Mac now uses a fixed IP address.""#),
        ])
        await h.start("how do I give my Mac a fixed IP address", mode: .guide)
        #expect(await waitsForTheUser(h))
        // Nothing happens on screen: the guide waits and asks the model nothing.
        await h.clock.advance(by: 20, step: 0.5)
        #expect(requests(h) == 1)
        #expect(await h.engine.state == .working)
        #expect(await h.engine.guideWaiting)

        // The user picks Manually: the menu's value changes.
        await h.show(changed: Harness.small, front: Self.settings, elements: Self.pane(configure: "Manually"))
        #expect(await h.drive(upTo: 10) { requests(h) == 2 })
        #expect(h.context(1).contains("the app's controls or values changed"))
        #expect(h.context(1).contains("If step 1 (Choose Manually) is done, write task done 1"))
        #expect(h.frameSeq(1) == (await h.frames.latest?.seq), "the next step is planned on the new screen")
        #expect(await waitsForTheUser(h))

        // The user types the address.
        await h.show(changed: Harness.small, front: Self.settings, elements: Self.pane(ip: "192.168.1.40", configure: "Manually"))
        let end = await h.finish()
        #expect(requests(h) == 3)
        #expect(end?.outcome.state == .done)
        #expect(end?.outcome.summary == "Your Mac now uses a fixed IP address.")
        #expect(h.recording.calls.isEmpty)

        // The island got the plan as rows, one step at a time.
        let rows = h.log.steps
        #expect(rows.first { $0.id == 1 }?.text == "Choose Manually")
        #expect(rows.contains(StepUpdate(id: 1, text: "Choose Manually", status: .active)))
        #expect(rows.contains(StepUpdate(id: 2, text: "Enter a fixed IP address", status: .pending)))
        #expect(rows.contains(StepUpdate(id: 1, text: "Choose Manually", status: .done)))
        #expect(rows.contains(StepUpdate(id: 2, text: "Enter a fixed IP address", status: .active)))
        #expect(rows.last == StepUpdate(id: 3, text: "Click OK", status: .active))
        // The old step's marks went before each new step.
        let clears = h.log.all.filter { if case .draw(let d) = $0.event { d.command == .clearDrawings } else { false } }
        #expect(clears.count == 2)
    }

    @Test func aWindowOpeningOrAnotherAppAdvancesWithoutAnElementTable() async throws {
        let h = try await Harness([Self.firstStep, Self.firstStep, .lines(#"done "ok""#)], front: Self.settings)
        await h.show(front: Self.settings)
        await h.start("show me", mode: .guide)
        #expect(await waitsForTheUser(h))
        await h.show(changed: Harness.small, front: Self.settings, windows: 2)
        #expect(await h.drive(upTo: 10) { requests(h) == 2 })
        #expect(h.context(1).contains("a window opened or closed"))
        #expect(await waitsForTheUser(h))
        await h.show(changed: Harness.small, front: Harness.finder, windows: 2)
        #expect(await h.drive(upTo: 10) { requests(h) == 3 })
        #expect(h.context(2).contains("another app came to the front"))
        _ = await h.finish()
    }

    @Test func pointerMovesCaretsAndAreasThatKeepMovingDoNotAdvance() async throws {
        let ticker = PixelRect(x: 600, y: 300, width: 600, height: 400)
        let h = try await Harness([Self.firstStep, .lines(#"done "ok""#)], front: Self.settings)
        // Without accessibility: a ticker kept changing before the task.
        for _ in 0..<3 { await h.show(changed: ticker, front: Self.settings) }
        await h.start("show me", mode: .guide)
        #expect(await waitsForTheUser(h))
        for _ in 0..<5 {
            await h.show(changed: PixelRect(x: 400, y: 400, width: 30, height: 30), front: Self.settings)  // pointer, caret
            await h.show(changed: ticker, front: Self.settings)
            await h.clock.advance(by: 2, step: 0.25)
        }
        #expect(requests(h) == 1)
        #expect(await h.engine.guideWaiting)
        // A pane switch repaints most of the screen.
        await h.show(changed: PixelRect(x: 240, y: 60, width: 1000, height: 700), front: Self.settings)
        #expect(await h.drive(upTo: 10) { requests(h) == 2 })
        #expect(h.context(1).contains("the screen changed"))
        _ = await h.finish()
    }

    @Test func withAnElementTableThePictureAloneNeverAdvances() async throws {
        let h = try await harness([Self.firstStep, .lines(#"done "ok""#)])
        await h.start("show me", mode: .guide)
        #expect(await waitsForTheUser(h))
        // The pointer sweeps across the screen; the controls stay the same.
        await h.show(changed: PixelRect(x: 0, y: 0, width: 1280, height: 800), front: Self.settings, elements: Self.pane())
        await h.clock.advance(by: 10, step: 0.25)
        #expect(requests(h) == 1)
        await h.engine.stop()
    }

    @Test func aChangeThatIsGoneOnceTheScreenSettlesDoesNotAdvance() async throws {
        let h = try await harness([Self.firstStep, .lines(#"done "ok""#)])
        await h.start("show me", mode: .guide)
        #expect(await waitsForTheUser(h))
        // A tooltip window comes and goes while the pointer rests on the mark.
        await h.show(changed: Harness.small, front: Self.settings, windows: 2, elements: Self.pane())
        await h.clock.advance(by: 0.2, step: 0.05)
        await h.show(changed: Harness.small, front: Self.settings, windows: 1, elements: Self.pane())
        await h.clock.advance(by: 10, step: 0.25)
        #expect(requests(h) == 1)
        #expect(await h.engine.guideWaiting)
        await h.engine.stop()
    }

    @Test func nextCountsTheStepDoneAndShowsTheNextOne() async throws {
        let h = try await harness([
            Self.firstStep, .lines(#"step 2 #3 "Type the address" keep"#), .lines(#"done "ok""#),
        ])
        await h.start("how do I set a fixed IP", mode: .guide)
        #expect(await waitsForTheUser(h))
        await h.engine.nextGuideStep()
        #expect(await h.drive(upTo: 10) { requests(h) == 2 })
        #expect(h.context(1).contains("The user pressed Next: step 1 (Choose Manually) counts as done."))
        #expect(h.context(1).contains("1. [done] Choose Manually"))
        #expect(h.context(1).contains("2. [todo] Enter a fixed IP address"))
        #expect(h.log.steps.contains(StepUpdate(id: 2, text: "Enter a fixed IP address", status: .active)))
        #expect(h.recording.calls.isEmpty)
        await h.engine.stop()
    }

    @Test func nextDoesNothingWhileTheModelIsStillWriting() async throws {
        let slow = FakeReply([.delay(5), .text(#"step 1 #2 "Here" keep"# + "\n")])
        let h = try await harness([slow, .lines(#"done "ok""#)])
        await h.start("show me", mode: .guide)
        await h.clock.advance(by: 1, step: 0.25)
        await h.engine.nextGuideStep()
        #expect(await waitsForTheUser(h))
        await h.clock.advance(by: 5, step: 0.25)
        #expect(requests(h) == 1, "the press before the step was shown was not taken as done")
        await h.engine.stop()
    }

    @Test func theUsersOwnClicksAndKeysNeverPauseAGuide() async throws {
        let h = try await harness([Self.firstStep, .lines(#"done "ok""#)])
        await h.start("show me", mode: .guide)
        #expect(await waitsForTheUser(h))
        await h.engine.userTookOver()
        #expect(await h.engine.state == .working)
        #expect(await h.engine.guideWaiting)
        #expect(!h.log.all.contains { if case .paused = $0.event { true } else { false } })
        await h.engine.stop()
    }

    @Test func waitingForTheUserIsNotWorkingTime() async throws {
        var limits = EngineLimits()
        limits.maxActiveSeconds = 20
        let h = try await harness([Self.firstStep, .lines(#"done "ok""#)], limits: limits)
        await h.start("show me", mode: .guide)
        #expect(await waitsForTheUser(h))
        await h.clock.advance(by: 120, step: 1)
        await h.show(changed: Harness.small, front: Self.settings, elements: Self.pane(configure: "Manually"))
        let end = await h.finish()
        #expect(end?.reason == .answered)
    }

    @Test func aGuideNobodyFollowsEndsAfterTheWaitLimit() async throws {
        var limits = EngineLimits()
        limits.guideWaitLimit = 60
        let h = try await harness([Self.firstStep], limits: limits)
        await h.start("show me", mode: .guide)
        #expect(await waitsForTheUser(h))
        let end = await h.finish(upTo: 120)
        #expect(end?.outcome.state == .done)
        #expect(end?.reason == .answered)
        #expect(requests(h) == 1)
    }

    @Test func stopEndsAGuideThatWaits() async throws {
        let h = try await harness([Self.firstStep])
        await h.start("show me", mode: .guide)
        #expect(await waitsForTheUser(h))
        await h.engine.stop()
        #expect(await h.engine.lastEnd?.reason == .stopped)
        #expect(!(await h.engine.guideWaiting))
        // A change after the stop starts nothing.
        await h.show(changed: Harness.small, front: Self.settings, elements: Self.pane(configure: "Manually"))
        await h.clock.advance(by: 5, step: 0.25)
        #expect(requests(h) == 1)
    }

    @Test func somethingTheUserSaysWhileWaitingGoesToTheModel() async throws {
        let h = try await harness([Self.firstStep, .lines(#"done "ok""#)])
        await h.start("show me", mode: .guide)
        #expect(await waitsForTheUser(h))
        await h.engine.say("I use Wi-Fi, not Ethernet")
        #expect(await h.drive(upTo: 10) { requests(h) == 2 })
        #expect(h.context(1).contains("I use Wi-Fi, not Ethernet"))
        _ = await h.finish()
    }

    @Test func aRoundThatShowsNothingIsAskedAgainAtOnce() async throws {
        let h = try await harness([.lines("click 795 315"), Self.firstStep, .lines(#"done "ok""#)])
        await h.start("show me", mode: .guide)
        #expect(await h.drive(upTo: 10) { requests(h) == 2 })
        #expect(h.context(1).contains("click 795 315 is not allowed in guide mode"))
        #expect(h.recording.calls.isEmpty)
        await h.engine.stop()
    }

    @Test func aGuideThatKeepsShowingNothingStops() async throws {
        let h = try await harness([.lines("click 1 1"), .lines("click 2 2"), .lines("click 3 3"), .lines("click 4 4")])
        await h.start("show me", mode: .guide)
        let end = await h.finish()
        #expect(end?.reason == .noProgress)
        #expect(h.recording.calls.isEmpty)
    }

    @Test func aQuestionWithoutStepsIsAnsweredOnce() async throws {
        let h = try await harness([
            .lines(#"answer #2 "This menu sets how your Mac gets its address.""#, #"done "answered""#)
        ])
        await h.start("what does Configure IPv4 do", mode: .guide)
        let end = await h.finish()
        #expect(end?.reason == .answered)
        #expect(requests(h) == 1)
        #expect(h.log.steps.isEmpty)
    }

    @Test func aNewPlanKeepsTheStepsAlreadyDone() async throws {
        let h = try await harness([
            Self.firstStep,
            .lines("task done 1", #"plan "Open Wi-Fi details" "Enter a fixed IP address""#, #"step 1 #1 "Here" keep"#),
            .lines(#"done "ok""#),
        ])
        await h.start("show me", mode: .guide)
        #expect(await waitsForTheUser(h))
        await h.show(changed: Harness.small, front: Self.settings, elements: Self.pane(configure: "Manually"))
        #expect(await h.drive(upTo: 10) { await h.engine.guideWaiting && requests(h) == 2 })
        let latest = Dictionary(h.log.steps.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
        #expect(latest[1] == StepUpdate(id: 1, text: "Choose Manually", status: .done))
        #expect(latest[2] == StepUpdate(id: 2, text: "Open Wi-Fi details", status: .active))
        #expect(latest[3] == StepUpdate(id: 3, text: "Enter a fixed IP address", status: .pending))
        await h.engine.stop()
    }
}
