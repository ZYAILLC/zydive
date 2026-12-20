import Foundation
import Synchronization
import TestSupport
import Testing

@testable import AppCore

/// The runner on its own: the single exit, checked line by line.
@Suite struct CommandRunnerTests {
    struct Kit {
        let clock = TestClock()
        let input: RecordingInput
        let users: ScriptedUsers
        let frames: FrameStore
        let probe = FakeProbe(front: Harness.finder)
        let judge: EngineJudge
        let runner: CommandRunner

        init(users: ScriptedUsers = ScriptedUsers(), duration: Double = 0, judge: EngineJudge = EngineJudge()) {
            input = RecordingInput(clock: clock, duration: duration)
            self.users = users
            self.judge = judge
            frames = FrameStore(clock: clock)
            runner = CommandRunner(
                gate: SafetyGate(judge: judge, clock: clock), input: input, userGate: users, clock: clock,
                frames: frames, probe: probe)
        }

        static let target = TargetProcess(pid: 100, startedAt: Date(timeIntervalSince1970: 1), bundleID: "com.apple.finder")

        func line(_ text: String, table: ElementTable? = nil) -> ParsedLine {
            CommandParser.parse(text, width: 1280, height: 800, elements: table)!.parsed!
        }

        func context(_ mode: RunMode = .background, frame: Frame? = nil, table: ElementTable? = nil) -> RunContext {
            RunContext(
                mode: mode, target: Self.target, app: Harness.finder, frame: frame, table: table, taskText: "tidy up",
                keysGoTo: mode == .takeover ? AppExpectation(Harness.finder) : nil)
        }
    }

    @Test func aRefusedLineNeverGetsAPermit() async {
        let k = Kit()
        let report = await k.runner.run(k.line("press cmd+control+q"), context: k.context())
        #expect(report.result.code == .denied)
        #expect(report.step == .hardDeny)
        #expect(!report.sent)
        #expect(k.input.calls.isEmpty)
        #expect(await k.runner.sentCount == 0)
    }

    @Test(arguments: [RunMode.dryRun, RunMode.guide])
    func dryRunAndGuideNeverCallTheBackend(mode: RunMode) async {
        let k = Kit()
        for text in ["click 100 200", "type \"hello\"", "open \"Notes\"", "wait 5000", "press cmd+a"] {
            let report = await k.runner.run(k.line(text), context: k.context(mode))
            #expect(!report.sent, "\(text)")
        }
        #expect(k.input.calls.isEmpty)
        #expect(k.clock.now() == 0)  // a dry-run wait does not wait
    }

    @Test func theSameLineHandedOverTwiceRunsOnce() async {
        let k = Kit()
        let line = k.line("scroll 640 400 0 3")
        let first = await k.runner.run(line, context: k.context())
        let again = await k.runner.run(line, context: k.context())
        #expect(first.performed)
        #expect(again.result.code == .permitRejected)
        #expect(k.input.calls.count == 1)
    }

    @Test func aStaleFrameIsNotActedOnNearAChange() async {
        let k = Kit()
        let planned = FakeScreen.frame(seq: 1, capturedAt: 0)
        await k.frames.ingest(.frame(planned))
        k.clock.advance(by: 2)
        await k.frames.ingest(
            .frame(FakeScreen.frame(seq: 2, capturedAt: 2, changed: PixelRect(x: 110, y: 190, width: 30, height: 30))))
        let near = await k.runner.run(k.line("click 100 200"), context: k.context(frame: planned))
        let far = await k.runner.run(k.line("click 900 700"), context: k.context(frame: planned))
        #expect(near.result.code == .staleTarget)
        #expect(far.performed)
        #expect(k.input.performedLines == ["click 900 700"])
    }

    @Test func aConfirmationRunsTheLineOnlyAfterAllow() async {
        let users = ScriptedUsers(.hold)
        let k = Kit(users: users)
        let table = ElementTable(id: "t1", frameSeq: 1, items: [1: el(1, "AXButton", title: "Send")], truncated: false)
        let notes = Mutex<[String]>([])
        let task = Task {
            await k.runner.run(k.line("press #1", table: table), context: k.context(table: table)) { note in
                notes.withLock { $0.append(String(describing: note).prefix(12).description) }
            }
        }
        #expect(await k.clock.waitForSleepers(1))
        #expect(k.input.calls.isEmpty)
        #expect(users.confirms.first?.kind == .send)
        users.answer(.allow)
        let report = await task.value
        #expect(report.answer == .allow)
        #expect(report.performed)
        let heard = notes.withLock { $0 }
        #expect(heard.count == 2)
    }

    @Test func noAnswerInTimeMeansNotRun() async {
        let users = ScriptedUsers(.hold)
        let k = Kit(users: users)
        let table = ElementTable(id: "t1", frameSeq: 1, items: [1: el(1, "AXButton", title: "Send")], truncated: false)
        let task = Task { await k.runner.run(k.line("press #1", table: table), context: k.context(table: table)) }
        #expect(await k.clock.waitForSleepers(1))
        k.clock.advance(by: 29.9)
        await Task.yield()
        k.clock.advance(by: 0.2)
        let report = await task.value
        #expect(report.result.code == .confirmTimeout)
        #expect(report.userWait >= 30)
        #expect(k.input.calls.isEmpty)
    }

    @Test func stopDuringAConfirmationSendsNothingAndLetsGo() async {
        let users = ScriptedUsers(.hold)
        let k = Kit(users: users)
        let table = ElementTable(id: "t1", frameSeq: 1, items: [1: el(1, "AXButton", title: "Send")], truncated: false)
        let task = Task { await k.runner.run(k.line("press #1", table: table), context: k.context(table: table)) }
        #expect(await k.clock.waitForSleepers(1))
        await k.runner.stop()
        users.answer(.allow)
        let report = await task.value
        #expect(report.result.code == .cancelled)
        #expect(k.input.calls.isEmpty)
        #expect(k.input.releaseAllCount == 1)
    }

    @Test func linesFromTwoOriginsRunOneAfterTheOther() async {
        let k = Kit(duration: 1)
        let a = Task { await k.runner.run(k.line("scroll 100 100 0 3"), context: k.context()) }
        #expect(await k.input.waitForCalls(0))
        #expect(await k.clock.waitForSleepers(1))
        var external = k.context()
        external.origin = .externalTool(name: "other agent")
        // As the MCP server runs them: it asks the user about each line itself.
        external.confirmEveryAction = false
        let b = Task { await k.runner.run(k.line("scroll 200 200 0 3"), context: external) }
        for _ in 0..<200 { await Task.yield() }
        #expect(k.input.inFlightCount == 1)  // the second waits for the first
        k.clock.advance(by: 1)
        _ = await a.value
        #expect(await k.clock.waitForSleepers(1))
        k.clock.advance(by: 1)
        _ = await b.value
        #expect(k.input.performedLines == ["scroll 100 100 0 3", "scroll 200 200 0 3"])
        #expect(k.input.calls[1].at >= 1)
    }

    @Test func keysGoBackToTheTargetOnceBeforeTheyAreRefused() async {
        let k = Kit()
        let terminal = AppRef(name: "Terminal", bundleID: "com.apple.Terminal", pid: 400)
        k.probe.set { $0.front = terminal }
        let back = await k.runner.run(k.line("press cmd+a"), context: k.context(.takeover))
        #expect(back.performed)
        #expect(k.probe.activations == ["Finder"])

        k.probe.set {
            $0.front = terminal
            $0.activateWorks = false
        }
        let refused = await k.runner.run(k.line("press cmd+a"), context: k.context(.takeover))
        #expect(refused.result.code == .targetNotFrontmost)
        #expect(k.input.calls.count == 1)
    }

    @Test func theFastLaneNeverFallsBackToAClick() async {
        let k = Kit()
        let field = el(2, "AXSearchField", title: "Search products")
        let table = ElementTable(id: "t1", frameSeq: 1, items: [2: field], truncated: false)
        k.input.enqueue(.failure(.accessibilityFailed, detail: "no focus"))
        let report = await k.runner.run(k.line("type #2 \"GEO\"", table: table), context: k.context(table: table))
        #expect(report.performed)
        #expect(k.input.calls.count == 2)
        #expect(k.input.calls[0].axOnly == true)
        #expect(k.input.calls[1].axOnly == false)
        let asked = k.judge.state.withLock { $0.asked.count }
        #expect(asked == 1)  // checked again, this time by the judge
    }

    @Test func aMovedElementIsStaleAndAGoneOneIsNotFound() async {
        let k = Kit()
        let table = ElementTable(id: "t1", frameSeq: 1, items: [1: el(1, "AXLink", title: "Docs"), 2: el(2, "AXLink", title: "Blog")], truncated: false)
        k.probe.set {
            $0.rereads[1] = .found(el(1, "AXLink", title: "Docs", x: 100, y: 160))
            $0.rereads[2] = .gone
        }
        let moved = await k.runner.run(k.line("press #1", table: table), context: k.context(table: table))
        let gone = await k.runner.run(k.line("press #2", table: table), context: k.context(table: table))
        #expect(moved.result.code == .staleTarget)
        #expect(gone.result.code == .notFound)
        #expect(k.input.calls.isEmpty)
    }

    /// A reader that can only tell "no longer the listed element" (no new
    /// place to compare) still stops the action, after an allowed confirmation too.
    @Test func anElementReportedChangedIsStaleEvenAfterTheUserAllowed() async {
        let k = Kit()
        let ok = el(1, "AXButton", title: "Delete", dialog: "Delete 12 files?", layer: .sheet)
        let table = ElementTable(id: "t1", frameSeq: 1, items: [1: ok], truncated: false)
        k.probe.set { $0.rereads[1] = .changed("frame changed") }
        let report = await k.runner.run(k.line("press #1", table: table), context: k.context(table: table))
        #expect(k.users.confirms.count == 1)
        #expect(report.answer == .allow)
        #expect(report.result.code == .staleTarget)
        #expect(report.result.detail?.contains("frame changed") == true)
        #expect(!report.sent)
        #expect(k.input.calls.isEmpty)
    }
}

@Suite struct FrameStoreTests {
    @Test func holdsAndChangesAreSeen() async {
        let clock = TestClock()
        let store = FrameStore(clock: clock)
        await store.ingest(.frame(FakeScreen.frame(seq: 1)))
        await store.ingest(.held(.excludedAppVisible))
        #expect(await store.isHeld)
        await store.ingest(.resumed)
        #expect(await !store.isHeld)
        let waiting = Task { await store.waitForChange(afterSeq: 1, since: 0, timeout: 1.5) }
        #expect(await clock.waitForSleepers(1))
        await store.ingest(.frame(FakeScreen.frame(seq: 2, changed: PixelRect(x: 0, y: 0, width: 0, height: 0))))
        await store.ingest(.frame(FakeScreen.frame(seq: 3, changed: PixelRect(x: 1, y: 1, width: 5, height: 5))))
        #expect(await waiting.value?.seq == 3)  // the heartbeat (empty change) did not count
    }

    @Test func waitingForAChangeEndsAfterTheTimeout() async {
        let clock = TestClock()
        let store = FrameStore(clock: clock)
        await store.ingest(.frame(FakeScreen.frame(seq: 1)))
        let waiting = Task { await store.waitForChange(afterSeq: 1, since: 0, timeout: 1.5) }
        #expect(await clock.waitForSleepers(1))
        clock.advance(by: 1.5)
        #expect(await waiting.value == nil)
    }

    /// A page that is loading keeps changing: the wait ends once nothing
    /// changed for the quiet time, or at its limit.
    @Test func waitingForQuietOutlastsALoadingPage() async {
        let clock = TestClock()
        let store = FrameStore(clock: clock)
        let change = PixelRect(x: 1, y: 1, width: 5, height: 5)
        await store.ingest(.frame(FakeScreen.frame(seq: 1, capturedAt: clock.now(), changed: change)))
        let waiting = Task { await store.waitForQuiet(0.3, timeout: 1.5) }
        #expect(await clock.waitForSleepers(1))
        clock.advance(by: 0.2)
        await store.ingest(.frame(FakeScreen.frame(seq: 2, capturedAt: clock.now(), changed: change)))
        #expect(await clock.waitForSleepers(1))
        clock.advance(by: 0.2)  // 0.4 s after the first change, 0.2 s after the second
        // A heartbeat is no change and does not restart the wait.
        await store.ingest(.frame(FakeScreen.frame(seq: 3, capturedAt: clock.now(), changed: PixelRect(x: 0, y: 0, width: 0, height: 0))))
        #expect(await clock.waitForSleepers(1))
        clock.advance(by: 0.1)
        await waiting.value
        #expect(clock.now() < 0.6)

        // Already quiet: no wait at all. Never quiet: the limit ends it.
        await store.waitForQuiet(0.3, timeout: 1.5)
        await store.waitForQuiet(0, timeout: 1.5)
    }
}

@Suite struct TaskStateMachineTests {
    @Test func movesFollowTheStateDiagram() {
        var m = TaskStateMachine()
        let script: [(TaskState, Bool)] = [
            (.working, false),  // idle cannot work before starting
            (.listening, true), (.starting, true), (.working, true), (.confirming, true),
            (.asking, false),
            (.paused, true),  // an unanswered confirmation pauses
            (.done, false), (.working, true), (.done, true),
            (.stopped, false),  // a finished task cannot stop
            (.starting, true), (.stopped, true),
        ]
        for (next, allowed) in script {
            let moved = m.move(to: next)
            #expect(moved == allowed, "\(next)")
        }
    }

    @Test func everyActiveStateCanStop() {
        for s in TaskStateMachine.active { #expect(TaskStateMachine.allows(s, .stopped)) }
        for s in TaskState.allCases where s.isTerminal || s == .idle || s == .listening {
            #expect(!TaskStateMachine.allows(s, .stopped))
        }
    }
}

@Suite struct RepeatGuardTests {
    @Test func aChangingScreenIsNotARepeat() {
        var g = RepeatGuard()
        for _ in 0..<5 {
            g.beginRound()
            let skipped = g.skips("click 10 10")
            let end = g.endRound(screenChanged: true)
            #expect(!skipped)
            #expect(end == .fine)
        }
    }

    @Test func warnOnceThenSkipThenStuck() {
        var g = RepeatGuard()
        var ends: [RepeatGuard.RoundEnd] = []
        var skips: [Bool] = []
        for _ in 0..<3 {
            g.beginRound()
            skips.append(g.skips("click 10 10"))
            ends.append(g.endRound(screenChanged: false))
        }
        #expect(skips == [false, false, true])
        #expect(ends == [.fine, .warn(["click 10 10"]), .stuck(["click 10 10"])])
    }
}
