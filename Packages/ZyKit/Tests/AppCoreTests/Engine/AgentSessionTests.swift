import Foundation
import Synchronization
import TestSupport
import Testing

@testable import AppCore

/// Requests from the island to the actions: "stop" and instant commands
/// without a model, everything else on the task loop, all through the one
/// command runner; the screen captured only while something may run.
@Suite struct AgentSessionTests {
    static let notes = AppRef(name: "Notes", bundleID: "com.apple.Notes", pid: 321)
    static let chat = AppRef(name: "WeChat", bundleID: "com.tencent.xinWeChat", pid: 654)

    /// The session wired to fakes: a manual clock, a fake screen feeding the
    /// frame store, the real gate and runner, recording input.
    struct Rig {
        let clock = TestClock()
        let screen: FakeScreen
        let frames: FrameStore
        let elements: ElementFeed
        let recording: RecordingInput
        let users: ScriptedUsers
        let probe: FakeProbe
        let gate: SafetyGate
        let runner: CommandRunner
        let session: AgentSession
        let heard: Heard

        init(users: ScriptedUsers = ScriptedUsers(), front: AppRef = AgentSessionTests.notes) async {
            screen = FakeScreen(clock: clock)
            frames = FrameStore(clock: clock)
            elements = ElementFeed(clock: clock)
            recording = RecordingInput(clock: clock)
            self.users = users
            probe = FakeProbe(front: front)
            gate = SafetySettingsFree.gate(clock)
            runner = CommandRunner(gate: gate, input: recording, userGate: users, clock: clock, frames: frames, probe: probe)
            let heard = Heard()
            self.heard = heard
            session = AgentSession(
                AgentWiring(
                    clock: clock, screen: screen, frames: frames, elements: elements, probe: probe, gate: gate,
                    runner: runner, userGate: users),
                pointer: { frame in (frame.width / 2, frame.height / 3) },
                onEvent: { e, _ in heard.events.withLock { $0.append(e) } })
            await frames.attach(screen)
            await Harness.warmUp()
        }

        /// Starts capture and shows one frame of `front`.
        func showFrame(front: AppRef = AgentSessionTests.notes) async {
            await session.warmUp(.display(id: nil))
            let frame = screen.sendFrame(changed: nil, frontApp: front)!
            for _ in 0..<10_000 where await frames.latest?.seq != frame.seq { await Task.yield() }
        }

        func request(_ text: String, mode: RunMode = .background, models: Result<PlanningModels, ModelSetupProblem>)
            -> AgentRequest
        {
            AgentRequest(text, mode: mode, models: models)
        }

        /// Reads `stream` to its end, driving the clock meanwhile.
        func collect(_ stream: AsyncStream<EngineEvent>, seconds: Double = 120) async -> [EngineEvent] {
            let box = Mutex<(events: [EngineEvent], done: Bool)>(([], false))
            let reader = Task {
                for await e in stream { box.withLock { $0.events.append(e) } }
                box.withLock { $0.done = true }
            }
            var t = 0.0
            while t < seconds, !box.withLock({ $0.done }) {
                await clock.advance(by: 0.05, step: 0.05)
                try? await Task.sleep(nanoseconds: 100_000)
                t += 0.05
            }
            reader.cancel()
            return box.withLock { $0.events }
        }
    }

    final class Heard: Sendable {
        let events = Mutex<[EngineEvent]>([])
    }

    enum SafetySettingsFree {
        static func gate(_ clock: any SessionClock) -> SafetyGate { SafetyGate(judge: nil, clock: clock) }
    }

    static func outcome(_ events: [EngineEvent]) -> TaskOutcome? {
        events.compactMap { if case .finished(let o) = $0 { o } else { nil } }.last
    }

    static func models(_ planner: FakePlanner) -> Result<PlanningModels, ModelSetupProblem> {
        .success(PlanningModels(planner: planner, judge: nil, key: "fake"))
    }

    // MARK: Instant commands

    @Test func anInstantScrollRunsThroughTheRunnerWithoutAskingAModel() async throws {
        let rig = await Rig()
        let planner = FakePlanner([], clock: rig.clock)
        await rig.showFrame()
        let start = await rig.session.start(rig.request("scroll down", models: Self.models(planner)))
        guard case .started(let stream, let route) = start else { Issue.record("\(start)"); return }
        #expect(route == .instant(.scroll(dx: 0, dy: 360)))
        let events = await rig.collect(stream)
        #expect(Self.outcome(events)?.state == .done)
        #expect(rig.recording.performedLines == ["scroll 640 266 0 360"], "at the pointer, three notches")
        #expect(planner.requests.isEmpty, "no model for an instant command")
        #expect(rig.heard.events.withLock { $0.count } == events.count, "every event also goes to the listener")
        // Finished: capture stops, nothing is captured while idle.
        for _ in 0..<1000 where rig.screen.isRunning { await Task.yield() }
        #expect(!rig.screen.isRunning)
        #expect(await !rig.session.isCapturing)
    }

    @Test func againRepeatsTheLastInstantScroll() async throws {
        let rig = await Rig()
        let planner = FakePlanner([], clock: rig.clock)
        await rig.showFrame()
        guard case .started(let first, _) = await rig.session.start(rig.request("scroll down", models: Self.models(planner)))
        else { Issue.record("not started"); return }
        _ = await rig.collect(first)
        await rig.showFrame()
        guard case .started(let again, let route) = await rig.session.start(rig.request("再来一次", models: Self.models(planner)))
        else { Issue.record("not started"); return }
        #expect(route == .instant(.repeatScroll(dx: 0, dy: 360, scale: 1)))
        _ = await rig.collect(again)
        #expect(rig.recording.performedLines.count == 2)
        #expect(rig.recording.performedLines.last == "scroll 640 266 0 360")
    }

    @Test(arguments: [RunMode.dryRun, .guide])
    func instantWordsInModesThatDoNotActGoToTheModelAndNothingActs(mode: RunMode) async throws {
        let rig = await Rig()
        let planner = FakePlanner([.lines("scroll 100 100 0 360", "done \"listed\"")], clock: rig.clock)
        await rig.showFrame()
        guard case .started(let stream, let route) = await rig.session.start(
            rig.request("scroll down", mode: mode, models: Self.models(planner)))
        else { Issue.record("not started"); return }
        #expect(route == .model)
        let events = await rig.collect(stream)
        #expect(Self.outcome(events) != nil)
        #expect(planner.requests.count >= 1)
        #expect(rig.recording.calls.isEmpty, "a dry run and explain mode never reach the input")
    }

    @Test func anInstantReturnInAChatAsksFirstAndDeclinedSendsNothing() async throws {
        let users = ScriptedUsers(.answer(.refuse))
        let rig = await Rig(users: users, front: Self.chat)
        rig.probe.set {
            $0.focus = FocusInfo(
                element: RuleElement(role: "AXTextArea", title: "Message", identifier: "chat-input"), inWebArea: false)
        }
        let planner = FakePlanner([], clock: rig.clock)
        await rig.showFrame(front: Self.chat)
        guard case .started(let stream, _) = await rig.session.start(rig.request("press return", models: Self.models(planner)))
        else { Issue.record("not started"); return }
        let events = await rig.collect(stream)
        #expect(users.confirms.count == 1, "Return in a chat may send")
        #expect(events.contains { if case .confirm = $0 { true } else { false } }, "the island is shown the question")
        #expect(rig.recording.calls.isEmpty)
        #expect(Self.outcome(events)?.state == .failed)
        #expect(Self.outcome(events)?.failure == .refused)
    }

    @Test func openNeedsNoFrame() async throws {
        let rig = await Rig()
        let planner = FakePlanner([], clock: rig.clock)
        guard case .started(let stream, let route) = await rig.session.start(rig.request("open Notes", models: Self.models(planner)))
        else { Issue.record("not started"); return }
        #expect(route == .instant(.open("Notes")))
        let events = await rig.collect(stream)
        #expect(Self.outcome(events)?.state == .done)
        #expect(rig.recording.performedLines == ["open \"Notes\""])
    }

    /// From the request to the action, on the real clock, with the frame
    /// already captured (the text box or the talk key started capture): the
    /// whole app path of an instant command stays far inside 0.3 s.
    @Test func anInstantCommandActsWellWithinTheBudget() async throws {
        let clock = SystemSessionClock()
        let screen = FakeScreen(clock: clock)
        let frames = FrameStore(clock: clock)
        let recording = RecordingInput(clock: clock)
        let gate = SafetyGate(judge: nil, clock: clock)
        let probe = FakeProbe(front: Self.notes)
        let runner = CommandRunner(gate: gate, input: recording, userGate: ScriptedUsers(), clock: clock, frames: frames, probe: probe)
        let session = AgentSession(
            AgentWiring(
                clock: clock, screen: screen, frames: frames, elements: ElementFeed(clock: clock), probe: probe,
                gate: gate, runner: runner, userGate: ScriptedUsers()),
            pointer: { ($0.width / 2, $0.height / 2) })
        await frames.attach(screen)
        await Harness.warmUp()
        var ms: [Double] = []
        for i in 0..<20 {
            await session.warmUp(.display(id: nil))
            let frame = screen.sendFrame(changed: nil, frontApp: Self.notes)!
            for _ in 0..<10_000 where await frames.latest?.seq != frame.seq { await Task.yield() }
            let started = clock.now()
            let text = i.isMultiple(of: 2) ? "scroll down" : "向上滚动一点"
            guard case .started(let stream, _) = await session.start(AgentRequest(text, mode: .background, models: .failure(.noModel)))
            else { Issue.record("not started"); return }
            for await e in stream { if case .finished = e { break } }
            guard let at = recording.calls.last?.at else { Issue.record("no action"); return }
            ms.append((at - started) * 1000)
        }
        #expect(recording.performed.count == 20)
        let sorted = ms.sorted()
        print(String(format: "INSTANT-PATH median %.2f ms, slowest %.2f ms (%d runs)", sorted[sorted.count / 2], sorted.last!, sorted.count))
        #expect(sorted[sorted.count / 2] < 300)
    }

    // MARK: Stop

    @Test func stopWordsStopTheRunningTaskWithoutAModel() async throws {
        let rig = await Rig()
        // A model that never answers: the task waits on it until stopped.
        let planner = FakePlanner([FakeReply([.stall])], clock: rig.clock)
        await rig.showFrame()
        guard case .started(let stream, _) = await rig.session.start(rig.request("tidy my desktop", models: Self.models(planner)))
        else { Issue.record("not started"); return }
        for _ in 0..<2000 where planner.requests.isEmpty {
            await rig.clock.advance(by: 0.05, step: 0.05)
            try? await Task.sleep(nanoseconds: 100_000)
        }
        let taken = await rig.session.start(rig.request("停下", models: Self.models(planner)))
        guard case .toRunningTask = taken else { Issue.record("\(taken)"); return }
        let events = await rig.collect(stream)
        #expect(Self.outcome(events)?.state == .stopped)
        #expect(planner.requests.count == 1, "stopping asks no model")
    }

    @Test func stopWithNothingRunningJustEnds() async throws {
        let rig = await Rig()
        guard case .started(let stream, let route) = await rig.session.start(
            rig.request("stop", models: .failure(.noModel)))
        else { Issue.record("not started"); return }
        #expect(route == .stop)
        let events = await rig.collect(stream)
        #expect(Self.outcome(events)?.state == .stopped)
        #expect(!rig.screen.isRunning, "stop starts no capture")
    }

    // MARK: Model tasks

    @Test func aModelThatCannotBeUsedStartsNothingAndCapturesNothing() async throws {
        let rig = await Rig()
        for problem in [ModelSetupProblem.consentNeeded, .noModel, .notSignedIn] {
            let start = await rig.session.start(rig.request("write a note", models: .failure(problem)))
            guard case .setupProblem(let p) = start else { Issue.record("\(start)"); continue }
            #expect(p == problem)
        }
        #expect(rig.screen.startedScopes.isEmpty)
        #expect(rig.recording.calls.isEmpty)
    }

    @Test func aModelTaskRunsOnTheLoopAndCaptureStopsWhenItEnds() async throws {
        let rig = await Rig()
        let planner = FakePlanner([.lines("press cmd+n"), .lines("done \"new note\"")], clock: rig.clock)
        let start = await rig.session.start(
            AgentRequest("make a new note", mode: .background, scope: .app(bundleID: "com.apple.Notes"), models: Self.models(planner)))
        guard case .started(let stream, .model) = start else { Issue.record("\(start)"); return }
        #expect(rig.screen.startedScopes == [.app(bundleID: "com.apple.Notes")], "the shared scope of the request")
        // Frames arrive while the task runs.
        let feeder = Task {
            while !Task.isCancelled {
                _ = rig.screen.sendFrame(changed: Harness.small, frontApp: Self.notes)
                try? await Task.sleep(nanoseconds: 2_000_000)
            }
        }
        let events = await rig.collect(stream)
        feeder.cancel()
        let outcome = Self.outcome(events)
        #expect(outcome?.state == .done || outcome?.state == .unverified, "\(String(describing: outcome))")
        #expect(rig.recording.performedLines == ["press cmd+n"])
        for _ in 0..<1000 where rig.screen.isRunning { await Task.yield() }
        #expect(!rig.screen.isRunning, "nothing captured once the task ended")
    }

    @Test func theSameModelChoiceKeepsItsLoopAndANewOneGetsANewLoop() async throws {
        let rig = await Rig()
        let a = FakePlanner([.lines("done \"a\"")], clock: rig.clock)
        let b = FakePlanner([.lines("done \"b\"")], clock: rig.clock)
        await rig.showFrame()
        guard case .started(let s1, _) = await rig.session.start(rig.request("first", models: .success(PlanningModels(planner: a, judge: nil, key: "a"))))
        else { Issue.record("not started"); return }
        _ = await rig.collect(s1)
        let first = await rig.session.currentEngine
        await rig.showFrame()
        guard case .started(let s2, _) = await rig.session.start(rig.request("second", models: .success(PlanningModels(planner: b, judge: nil, key: "b"))))
        else { Issue.record("not started"); return }
        _ = await rig.collect(s2)
        let second = await rig.session.currentEngine
        #expect(first != nil && second != nil && first !== second)
        #expect(b.requests.count == 1, "the second task asked its own model")
    }

    // MARK: Capture scope

    /// The text box opened with the whole screen shared; the user narrowed
    /// sharing to one app before the request: the old capture stops, its
    /// frames are dropped, and only the app is captured.
    @Test func aNarrowerScopeWhileCaptureIsWarmRestartsTheCapture() async throws {
        let rig = await Rig()
        await rig.session.warmUp(.display(id: nil))
        let frame = rig.screen.sendFrame(changed: nil, frontApp: Self.notes)!
        for _ in 0..<10_000 where await rig.frames.latest?.seq != frame.seq { await Task.yield() }
        #expect(await rig.frames.latest != nil)

        await rig.session.warmUp(.app(bundleID: "com.apple.Notes"))
        #expect(rig.screen.startedScopes == [.display(id: nil), .app(bundleID: "com.apple.Notes")])
        #expect(rig.screen.stopCount == 1)
        #expect(rig.screen.isRunning)
        #expect(await rig.frames.latest == nil, "no frame of the whole screen is left to plan on")
        #expect(await rig.session.isCapturing)

        // The same scope again: capture just goes on.
        await rig.session.warmUp(.app(bundleID: "com.apple.Notes"))
        #expect(rig.screen.startedScopes.count == 2 && rig.screen.stopCount == 1)
    }

    @Test func aModelTaskStartedWithANewScopeRunsOnlyOnThatScope() async throws {
        let rig = await Rig()
        // Warm on the whole screen, with another app's frame already in.
        await rig.session.warmUp(.display(id: nil))
        let wide = rig.screen.sendFrame(changed: nil, frontApp: Self.chat)!
        for _ in 0..<10_000 where await rig.frames.latest?.seq != wide.seq { await Task.yield() }
        let planner = FakePlanner([.lines("done \"ok\"")], clock: rig.clock)
        let start = await rig.session.start(
            AgentRequest("tidy up", mode: .background, scope: .app(bundleID: "com.apple.Notes"), models: Self.models(planner)))
        guard case .started(let stream, .model) = start else { Issue.record("\(start)"); return }
        #expect(rig.screen.startedScopes.last == .app(bundleID: "com.apple.Notes"))
        #expect(rig.screen.stopCount == 1)
        let feeder = Task {
            while !Task.isCancelled {
                _ = rig.screen.sendFrame(changed: Harness.small, frontApp: Self.notes)
                try? await Task.sleep(nanoseconds: 2_000_000)
            }
        }
        _ = await rig.collect(stream)
        feeder.cancel()
        #expect(!planner.requests.isEmpty)
        #expect(planner.requests.allSatisfy { $0.frame?.frontApp?.bundleID == "com.apple.Notes" })
    }

    // MARK: Words while a task runs

    /// An instant command waiting on a confirmation hears a spoken "stop".
    @Test func spokenStopReachesAnInstantCommand() async throws {
        let users = ScriptedUsers(.hold)
        let rig = await Rig(users: users, front: Self.chat)
        rig.probe.set {
            $0.focus = FocusInfo(
                element: RuleElement(role: "AXTextArea", title: "Message", identifier: "chat-input"), inWebArea: false)
        }
        await rig.showFrame(front: Self.chat)
        guard case .started(let stream, .instant) = await rig.session.start(
            rig.request("press return", models: .failure(.noModel)))
        else { Issue.record("not an instant command"); return }
        for _ in 0..<2000 where users.confirms.isEmpty {
            await rig.clock.advance(by: 0.01, step: 0.01)
            try? await Task.sleep(nanoseconds: 100_000)
        }
        #expect(users.confirms.count == 1)
        #expect(await rig.session.say("停下"))
        let events = await rig.collect(stream, seconds: 5)
        #expect(Self.outcome(events)?.state == .stopped)
        #expect(rig.recording.calls.isEmpty)
    }

    @Test func otherWordsDoNotStopAnInstantCommand() async throws {
        let users = ScriptedUsers(.hold)
        let rig = await Rig(users: users, front: Self.chat)
        rig.probe.set {
            $0.focus = FocusInfo(
                element: RuleElement(role: "AXTextArea", title: "Message", identifier: "chat-input"), inWebArea: false)
        }
        await rig.showFrame(front: Self.chat)
        guard case .started(let stream, .instant) = await rig.session.start(
            rig.request("press return", models: .failure(.noModel)))
        else { Issue.record("not an instant command"); return }
        for _ in 0..<2000 where users.confirms.isEmpty {
            await rig.clock.advance(by: 0.01, step: 0.01)
            try? await Task.sleep(nanoseconds: 100_000)
        }
        #expect(await rig.session.say("what time is it"))
        #expect(await rig.session.isRunning)
        users.answer(.refuse)
        let events = await rig.collect(stream, seconds: 5)
        #expect(Self.outcome(events)?.failure == .refused)
    }

    /// A new request replaces an instant command that waits on a
    /// confirmation: the old one's stream ends as stopped, and its late end
    /// never reaches the new request's stream.
    @Test func aReplacedInstantCommandNeverEndsTheNextRequest() async throws {
        let users = ScriptedUsers(.hold)
        let rig = await Rig(users: users, front: Self.chat)
        rig.probe.set {
            $0.focus = FocusInfo(
                element: RuleElement(role: "AXTextArea", title: "Message", identifier: "chat-input"), inWebArea: false)
        }
        await rig.showFrame(front: Self.chat)
        guard case .started(let first, .instant) = await rig.session.start(
            rig.request("press return", models: .failure(.noModel)))
        else { Issue.record("not an instant command"); return }
        for _ in 0..<2000 where users.confirms.isEmpty {
            await rig.clock.advance(by: 0.01, step: 0.01)
            try? await Task.sleep(nanoseconds: 100_000)
        }
        #expect(users.confirms.count == 1)
        guard case .started(let second, .instant) = await rig.session.start(
            rig.request("open Notes", models: .failure(.noModel)))
        else { Issue.record("not an instant command"); return }
        // The old command winds down only now.
        users.answer(.refuse)
        let firstEvents = await rig.collect(first, seconds: 5)
        #expect(Self.outcome(firstEvents)?.state == .stopped)
        let secondEvents = await rig.collect(second, seconds: 5)
        let ends = secondEvents.compactMap { if case .finished(let o) = $0 { o } else { nil } }
        #expect(ends.map(\.state) == [.done], "\(ends)")
        #expect(rig.recording.performedLines == ["open \"Notes\""])
        #expect(await !rig.session.isRunning)
    }

    @Test func wordsWithNothingRunningAreNotTaken() async {
        let rig = await Rig()
        #expect(await !rig.session.say("stop"))
    }

    @Test func settingsOfTheRequestReachTheGate() async throws {
        let rig = await Rig()
        let planner = FakePlanner([], clock: rig.clock)
        await rig.showFrame()
        var request = rig.request("scroll down", models: Self.models(planner))
        request.safety = SafetySettings(askMeFirst: false, confirmTimeout: 15)
        guard case .started(let stream, _) = await rig.session.start(request) else { Issue.record("not started"); return }
        _ = await rig.collect(stream)
        #expect(await rig.gate.settings.askMeFirst == false)
        #expect(await rig.gate.settings.confirmTimeout == 15)
    }
}
