import AppCore
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import Synchronization
import TestSupport
import Testing

@testable import MacBridge

// The whole agent against FixtureApp, for the end-to-end task tests: a
// scripted model in place of a real one, and everything else real: capture
// of FixtureApp only (one-app scope, with the password mask), the element
// reader, the target probe, the input backend, the safety gate, the command
// runner and the task loop. A stand-in answers the island's confirmations.
//
// Nothing is sent to any model: the scripted model only reads the request
// (its element table, and in the masking test its picture) in memory.
// Nothing but the FixtureApp process this rig starts is captured, read or
// driven.

// MARK: - Availability

enum AgentLive {
    /// Why the end-to-end task tests cannot run in this process, or nil.
    static let unavailableReason: String? = {
        if let off = LiveTests.offReason { return off }
        if let reason = FixtureAppSession.unavailableReason { return reason }
        if !CGPreflightScreenCaptureAccess() { return "this process has no Screen Recording permission" }
        if !CGPreflightPostEventAccess() { return "this process may not post input events (Accessibility)" }
        return nil
    }()

    /// Why FixtureApp cannot be seen or used right now (the screen is locked
    /// or the display asleep: nothing is captured, and accessibility shows
    /// no windows), or nil. Checked for every test, since it changes.
    static var screenReason: String? {
        let system = LiveCaptureSystem()
        if system.isScreenLocked() { return "the screen is locked" }
        if system.isDisplayAsleep(CGMainDisplayID()) { return "the display is asleep" }
        return nil
    }

    /// True when the test may run; otherwise prints a SKIPPED line for it.
    static func ready(_ test: String) -> Bool {
        if let reason = unavailableReason ?? screenReason {
            printSkipped(test, reason: reason)
            return false
        }
        return true
    }
}

// MARK: - The scripted model

/// What the scripted model sees of one request.
struct ModelTurn: Sendable {
    /// 1 for the first request of the rig.
    let number: Int
    let request: PlanRequest

    var table: ElementTable? { request.table }

    /// The listed element with this accessibility identifier.
    func element(_ identifier: String) -> UIElementInfo? {
        table?.items.values.filter { $0.identifier == identifier }.min { $0.id < $1.id }
    }

    /// Its number in the table (`#N`).
    func n(_ identifier: String) -> Int? { element(identifier)?.id }

    /// The first listed element whose title or label contains every one of `words`.
    func named(_ words: String...) -> UIElementInfo? {
        table?.items.values.sorted { $0.id < $1.id }.first { e in
            let name = [e.title, e.label].compactMap { $0 }.joined(separator: " ")
            return words.allSatisfy { name.contains($0) }
        }
    }
}

/// A model that answers from a script instead of a network.
///
/// The script is a list of steps. Each request goes to the current step:
/// a step that returns text sends it and the script moves on; a step that
/// returns nil (what it needs is not on screen yet) sends `wait 300` and is
/// tried again next time. After the last step every reply is `done`.
final class ScriptedModel: Planner {
    typealias Step = @Sendable (ModelTurn) -> String?

    let info = ModelInfo.fake
    private let steps: [Step]
    private let finish: String
    private let state = Mutex<(next: Int, requests: [PlanRequest])>((0, []))

    init(_ steps: [Step], finish: String = "done \"finished\"") {
        self.steps = steps
        self.finish = finish
    }

    var requests: [PlanRequest] { state.withLock { $0.requests } }

    func stream(_ request: PlanRequest) -> AsyncThrowingStream<PlanEvent, any Error> {
        let (number, step) = state.withLock { s -> (Int, Step?) in
            s.requests.append(request)
            return (s.requests.count, s.next < steps.count ? steps[s.next] : nil)
        }
        var reply = finish
        if let step {
            if let text = step(ModelTurn(number: number, request: request)) {
                reply = text
                state.withLock { $0.next += 1 }
            } else {
                reply = "wait 300"
            }
        }
        let text = reply.hasSuffix("\n") ? reply : reply + "\n"
        return AsyncThrowingStream { c in
            c.yield(.text(text))
            c.yield(.finished)
            c.finish()
        }
    }
}

// MARK: - The island's confirmations

/// Stands in for the island: records every confirmation and answers as the
/// test says, in order (the last answer repeats), or holds it until the
/// test answers.
final class IslandStandIn: UserGate {
    enum Answer: Sendable {
        case allow, refuse
        /// Waits until `answer(_:)`.
        case hold
    }

    private struct State {
        var answers: [Answer]
        var asked: [ConfirmRequest] = []
        var waiting: CheckedContinuation<ConfirmAnswer, Never>?
        var questions: [QuestionRequest] = []
    }

    private let state: Mutex<State>
    private let decide: (@Sendable (ConfirmRequest) -> Answer)?

    init(_ answers: Answer...) {
        state = Mutex(State(answers: answers.isEmpty ? [.refuse] : answers))
        decide = nil
    }

    /// Answers each confirmation by what it is about.
    init(deciding: @escaping @Sendable (ConfirmRequest) -> Answer) {
        state = Mutex(State(answers: [.refuse]))
        decide = deciding
    }

    var asked: [ConfirmRequest] { state.withLock { $0.asked } }
    var questions: [QuestionRequest] { state.withLock { $0.questions } }

    /// Answers the confirmation that is being held.
    func answer(_ a: ConfirmAnswer) {
        let c = state.withLock { s -> CheckedContinuation<ConfirmAnswer, Never>? in
            defer { s.waiting = nil }
            return s.waiting
        }
        c?.resume(returning: a)
    }

    var isHolding: Bool { state.withLock { $0.waiting != nil } }

    func confirm(_ request: ConfirmRequest) async -> ConfirmAnswer {
        let decided = decide?(request)
        let answer = state.withLock { s -> Answer in
            s.asked.append(request)
            if let decided { return decided }
            return s.answers.count > 1 ? s.answers.removeFirst() : s.answers[0]
        }
        switch answer {
        case .allow: return .allow
        case .refuse: return .refuse
        case .hold:
            return await withTaskCancellationHandler {
                await withCheckedContinuation { c in state.withLock { $0.waiting = c } }
            } onCancel: {
                self.answer(.timeout)
            }
        }
    }

    func choose(_ request: QuestionRequest) async -> String? {
        state.withLock { $0.questions.append(request) }
        return nil
    }
}

/// Collects the engine's events.
final class EngineRecord: Sendable {
    private let events = Mutex<[EngineEvent]>([])
    private let task = Mutex<Task<Void, Never>?>(nil)

    init(_ stream: AsyncStream<EngineEvent>) {
        let t = Task { [weak self] in
            for await e in stream { self?.events.withLock { $0.append(e) } }
        }
        task.withLock { $0 = t }
    }

    deinit { task.withLock { $0?.cancel() } }

    var all: [EngineEvent] { events.withLock { $0 } }
    var states: [TaskState] { all.compactMap { if case .state(let s) = $0 { s } else { nil } } }
    var steps: [StepUpdate] { all.compactMap { if case .step(let s) = $0 { s } else { nil } } }
}

// MARK: - Frames to the store and to the element reader

/// Passes the capture's events on to the frame store, and starts the
/// element read for every frame before the frame is passed on, so a table
/// for a frame is under way by the time planning asks for it.
final class FramePump: ScreenSource {
    let events: AsyncStream<ScreenEvent>
    private let task: Task<Void, Never>

    init(_ source: AsyncStream<ScreenEvent>, onFrame: @escaping @Sendable (Frame) async -> Void) {
        let (stream, sink) = AsyncStream<ScreenEvent>.makeStream()
        events = stream
        task = Task {
            for await e in source {
                if case .frame(let f) = e { await onFrame(f) }
                sink.yield(e)
            }
            sink.finish()
        }
    }

    deinit { task.cancel() }

    func start(_ scope: ShareScope) async throws {}
    func stop() async { task.cancel() }
}

// MARK: - The rig

struct RigOptions {
    var section: String
    var mode: RunMode = .background
    var safety = SafetySettings()
    /// Bring FixtureApp to the front before the task (otherwise it stays
    /// behind whatever app is in front).
    var front = false
    /// The fast judge for the safety gate (a scripted one: no model is asked).
    var judge: (any Judge)?
    /// Opens apps and links in place of Launch Services, so a test never
    /// opens the user's browser.
    var opener: (any AppOpening)?
}

/// One FixtureApp process and the agent wired to it.
final class AgentRig: @unchecked Sendable {
    // @unchecked: every stored property is set once in init; `tap` is only
    // set before the task starts and read when the rig closes.

    let options: RigOptions
    let fixture: FixtureAppSession
    let ax: FixtureAX
    let target: TargetProcess
    let clock = SystemSessionClock()
    let mask: PasswordMask
    let capture: ScreenCapture
    let pump: FramePump
    let frames: FrameStore
    let feed: ElementFeed
    let reader: AXWorker
    let refresher: ElementRefresher
    let probe: MacTargetProbe
    let stop = InputStopSignal()
    let input: MacInputBackend
    let takeover: TakeoverInputBackend?
    let island: IslandStandIn
    let model: ScriptedModel
    let gate: SafetyGate
    let runner: CommandRunner
    let engine: TaskEngine
    let record: EngineRecord
    private(set) var tap: UserInputTap?
    /// The app in front and the pointer before the rig, put back on close.
    private let userFront = NSWorkspace.shared.frontmostApplication
    private let userPointer = CGEvent(source: nil)?.location ?? .zero

    init(_ options: RigOptions, model: ScriptedModel, island: IslandStandIn) async throws {
        self.options = options
        self.model = model
        self.island = island
        let app = try #require(FixtureAppSession.appURL)
        // Normal windows: one-app capture takes only an app with a window at
        // the normal level (a floating FixtureApp has none).
        fixture = try await FixtureAppSession(app: app, section: options.section, floating: false)
        ax = FixtureAX(pid: fixture.pid)
        target = try #require(ProcessLookup.target(pid: fixture.pid))

        mask = PasswordMask.live(neverLook: MaskLive.neverLook())
        mask.setTarget(target)
        var settings = ScreenCaptureSettings()
        settings.appWait = 3
        capture = ScreenCapture(clock: clock, masker: mask, settings: settings)
        reader = AXWorker()
        feed = ElementFeed(clock: clock)
        let refresher = ElementRefresher(reader: reader, feed: feed)
        self.refresher = refresher
        let target = self.target
        pump = FramePump(capture.events) { frame in
            // Only FixtureApp is read: no other app's dialog, whatever is in front.
            await refresher.frameArrived(ElementReadRequest(frameSeq: frame.seq, mapping: frame.mapping, target: target))
        }
        frames = FrameStore(clock: clock)
        await frames.attach(pump)
        probe = MacTargetProbe(reader: reader)
        await probe.setTarget(target)

        var environment = InputEnvironment(clock: clock, stop: stop)
        if let opener = options.opener { environment.opener = opener }
        if options.mode == .takeover {
            let wired = Takeover.makeBackend(
                environment, takeover: TakeoverEnvironment(frontmostPID: { MacTargetProbe.frontPID() }, watchInterval: 0.05))
            takeover = wired
            input = wired.backend
        } else {
            takeover = nil
            input = MacInputBackend(environment: environment)
        }
        gate = SafetyGate(settings: options.safety, judge: options.judge, clock: clock)
        runner = CommandRunner(gate: gate, input: input, userGate: island, clock: clock, frames: frames, probe: probe)
        engine = TaskEngine(
            EngineDependencies(
                planner: model, judge: nil, runner: runner, userGate: island, frames: frames, elements: feed, probe: probe,
                clock: clock))
        record = EngineRecord(engine.events)

        if options.front {
            TakeoverEnvironment.bringForward(fixture.pid)
            _ = await eventually(5) { MacTargetProbe.frontPID() == self.fixture.pid }
        }
        do {
            try await capture.start(app: target)
        } catch {
            let system = LiveCaptureSystem()
            let windows = system.windows(of: target.pid)
            Issue.record("capture did not start: \(error); windows \(windows), displays \(system.displays())")
            fixture.terminate()
            throw error
        }
    }

    /// Watches the user's mouse and keyboard as the app does: input stops and
    /// the task pauses when the user takes over.
    func watchUser() -> Bool {
        let relay = StopRelay(input: stop, release: {})
        let engine = self.engine
        let t = UserInputTap(
            clock: clock, input: stop, relay: relay,
            handlers: UserInputTap.Handlers(onTakeover: { _ in Task { await engine.userTookOver() } }))
        guard t.start() else { return false }
        t.setTask(TakeoverWatch.TaskContext(state: .working, mode: options.mode, target: fixture.pid))
        tap = t
        return true
    }

    /// Waits until a frame newer than `time` (clock seconds) is in the store.
    func frame(after time: Double, seconds: Double = 5) async -> Frame? {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if let f = await frames.latest, f.capturedAt > time { return f }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }

    /// Runs one task until it ends, at most `seconds`; a task still running
    /// then is stopped. Returns how it ended.
    func run(_ text: String, seconds: Double = 40) async -> EngineEnd? {
        guard await engine.start(TaskRequest(text, mode: options.mode)) else { return nil }
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if let end = await engine.lastEnd { return end }
            try? await Task.sleep(for: .milliseconds(50))
        }
        await engine.stop()
        return await engine.lastEnd
    }

    /// Ends everything the rig started and puts the front app and pointer back.
    func close() async {
        await engine.stop()
        tap?.stop()
        await capture.stop()
        await frames.detach()
        await refresher.drain()
        mask.endSession()
        await reader.restoreManualAccessibility()
        fixture.terminate()
        if options.front || options.mode == .takeover {
            CGWarpMouseCursorPosition(userPointer)
            _ = userFront?.activate()
        }
    }

    /// Runs `body` with a rig, always closing it, and prints how long it took.
    static func with(
        _ name: String, _ options: RigOptions, model: ScriptedModel, island: IslandStandIn = IslandStandIn(),
        _ body: (AgentRig) async throws -> Void
    ) async throws {
        let started = Date()
        let rig = try await AgentRig(options, model: model, island: island)
        do {
            try await body(rig)
        } catch {
            await rig.close()
            print(String(format: "E2E-TIMING %@ %.2f s (error)", name, Date().timeIntervalSince(started)))
            throw error
        }
        if ProcessInfo.processInfo.environment["ZY_E2E_VERBOSE"] == "1" {
            print(rig.describe())
            if let read = await rig.refresher.lastRead {
                print("E2E-READ visited \(read.visited), stop \(String(describing: read.stop)), \(read.seconds) s, \(read.table?.items.count ?? -1) items")
            }
            let windows = rig.ax.windows.count
            print("E2E-WINDOWS ax \(windows), cg \(LiveCaptureSystem().windows(of: rig.fixture.pid))")
        }
        await rig.close()
        print(String(format: "E2E-TIMING %@ %.2f s", name, Date().timeIntervalSince(started)))
    }

    /// What the model was shown, request by request (for debugging with
    /// `ZY_E2E_VERBOSE=1`): the table's elements without their values, and
    /// the feedback part of the context.
    func describe() -> String {
        var out: [String] = []
        for (i, r) in model.requests.enumerated() {
            let items = (r.table?.items.values.sorted { $0.id < $1.id } ?? []).map { e in
                "#\(e.id) \(e.role) \(e.identifier ?? "-") \"\(e.title ?? e.label ?? "")\" \(e.rect.x),\(e.rect.y)"
            }
            let frame = r.frame.map { "frame \($0.seq) \($0.width)x\($0.height) app \($0.frontApp?.pid ?? 0)" } ?? "no frame"
            out.append("E2E-REQUEST \(i + 1): \(frame), table \(r.table?.id ?? "none") (\(items.count))")
            out.append(contentsOf: items.prefix(60).map { "    " + $0 })
            let feedback = r.context.components(separatedBy: "\n").filter { $0.contains("failed") || $0.contains("refused") || $0.contains("declined") }
            out.append(contentsOf: feedback.map { "    feedback: " + $0 })
        }
        return out.joined(separator: "\n")
    }

    // MARK: Looking at FixtureApp

    /// Global frame (Quartz points) of FixtureApp's element `identifier`.
    func globalFrame(_ identifier: String) async throws -> CGRect {
        try #require(MaskLive.frame(try await ax.waitForElement(identifier)), "\(identifier) has no frame")
    }

    /// Sets the position of FixtureApp's window `identifier` (for example `window-main`).
    func moveWindow(_ identifier: String, by dx: Double, _ dy: Double) async throws -> AXError {
        let w = try await ax.waitForElement(identifier)
        let frame = try #require(MaskLive.frame(w))
        var p = CGPoint(x: frame.minX + dx, y: frame.minY + dy)
        let value = try #require(AXValueCreate(.cgPoint, &p))
        return AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, value)
    }

    /// The process in front is not FixtureApp.
    var fixtureInBackground: Bool { MacTargetProbe.frontPID() != fixture.pid }
}
