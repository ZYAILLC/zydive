import Foundation
import Synchronization
import TestSupport
import Testing

@testable import AppCore

/// Live facts about a made-up target app, set by the test.
final class FakeProbe: TargetProbe {
    struct State {
        var front: AppRef?
        /// What `activate` does: bring the expected app forward, or fail.
        var activateWorks = true
        var activations: [String] = []
        var openApps: [String: AppRef] = [:]
        var focus: FocusInfo?
        var rereads: [Int: ElementRecheck] = [:]
        var webArea: [Int: Bool] = [:]
        /// Front app reported once by the next `frontApp()` call.
        var frontOnce: AppRef?
        /// macOS secure input is on.
        var secure = false
        /// How often secure input was read.
        var secureReads = 0
        /// The element under any point.
        var hit: PointHit?
    }

    let state: Mutex<State>

    init(front: AppRef? = nil) { state = Mutex(State(front: front)) }

    func set(_ change: (inout State) -> Void) { state.withLock { change(&$0) } }
    var activations: [String] { state.withLock { $0.activations } }

    func frontApp() async -> AppRef? {
        state.withLock { s in
            if let once = s.frontOnce {
                s.frontOnce = nil
                return once
            }
            return s.front
        }
    }

    func activate(_ app: AppExpectation) async -> Bool {
        state.withLock { s in
            s.activations.append(app.name)
            guard s.activateWorks else { return false }
            s.front = AppRef(name: app.name, bundleID: app.bundleID, pid: app.pid ?? 999)
            return true
        }
    }

    func appForOpen(_ target: String) async -> AppRef? { state.withLock { $0.openApps[target] } }
    func secureInput() async -> Bool {
        state.withLock { s in
            s.secureReads += 1
            return s.secure
        }
    }
    func element(atX x: Int, y: Int, frame: Frame) async -> PointHit? {
        state.withLock { s in s.hit.map { PointHit(x: x, y: y, element: $0.element, rect: $0.rect, inWebArea: $0.inWebArea) } }
    }
    func focus() async -> FocusInfo? { state.withLock { $0.focus } }
    func reread(_ element: UIElementInfo, in table: ElementTable) async -> ElementRecheck {
        state.withLock { $0.rereads[element.id] ?? .found(element) }
    }
    func webArea(of table: ElementTable) async -> [Int: Bool] { state.withLock { $0.webArea } }
}

/// The island, scripted: answers confirmations and questions as told, or
/// holds them until the test answers.
final class ScriptedUsers: UserGate {
    enum Confirm: Sendable {
        case answer(ConfirmAnswer)
        /// Waits until `answer(_:)`; never answers on its own.
        case hold
    }

    struct State {
        var confirm: Confirm = .answer(.allow)
        var confirms: [ConfirmRequest] = []
        var waiting: CheckedContinuation<ConfirmAnswer, Never>?
        var choices: [String?] = []
        var questions: [QuestionRequest] = []
    }

    let state = Mutex(State())

    init(_ confirm: Confirm = .answer(.allow)) { state.withLock { $0.confirm = confirm } }

    var confirms: [ConfirmRequest] { state.withLock { $0.confirms } }
    var questions: [QuestionRequest] { state.withLock { $0.questions } }

    func choose(answers: [String?]) { state.withLock { $0.choices = answers } }

    /// Answers the confirmation that is waiting.
    func answer(_ a: ConfirmAnswer) {
        let c = state.withLock { s -> CheckedContinuation<ConfirmAnswer, Never>? in
            defer { s.waiting = nil }
            return s.waiting
        }
        c?.resume(returning: a)
    }

    func confirm(_ request: ConfirmRequest) async -> ConfirmAnswer {
        let mode = state.withLock { s -> Confirm in
            s.confirms.append(request)
            return s.confirm
        }
        switch mode {
        case .answer(let a): return a
        case .hold:
            return await withCheckedContinuation { c in state.withLock { $0.waiting = c } }
        }
    }

    func choose(_ request: QuestionRequest) async -> String? {
        state.withLock { s in
            s.questions.append(request)
            return s.choices.isEmpty ? nil : s.choices.removeFirst()
        }
    }
}

/// The fast judge, scripted per question kind. A nil score throws.
final class EngineJudge: Judge {
    struct State {
        var risk: @Sendable (String) -> JudgeAnswer? = { _ in JudgeAnswer(score: 0.1, kind: .other) }
        var done: Double? = 0.9
        /// When set, decides the completion score from the frame the judge sees.
        var doneByFrame: (@Sendable (Frame?) -> Double?)?
        var plan: Double? = 0.9
        /// Clock seconds every completion check takes.
        var doneDelay: Double = 0
        var asked: [JudgeQuestion] = []
    }

    struct Failure: Error {}
    let state = Mutex(State())
    /// The harness's clock, for `doneDelay`.
    let clock = Mutex<(any SessionClock)?>(nil)

    init(done: Double? = 0.9) { state.withLock { $0.done = done } }

    var doneQuestions: Int {
        state.withLock { $0.asked.filter { if case .done = $0 { true } else { false } }.count }
    }

    func ask(_ question: JudgeQuestion, context: JudgeContext) async throws -> JudgeAnswer {
        let s = state.withLock { s -> State in
            s.asked.append(question)
            return s
        }
        switch question {
        case .risk(let action):
            if let a = s.risk(action) { return a }
        case .done:
            if s.doneDelay > 0, let clock = clock.withLock({ $0 }) { try await clock.sleep(seconds: s.doneDelay) }
            if let decide = s.doneByFrame {
                if let d = decide(context.frame) { return JudgeAnswer(score: d) }
            } else if let d = s.done {
                return JudgeAnswer(score: d)
            }
        case .planStillValid:
            if let p = s.plan { return JudgeAnswer(score: p) }
        }
        throw Failure()
    }
}

/// Input that records every call and lets the screen react to what ran.
final class ReactingInput: InputBackend {
    let recording: RecordingInput
    private let reaction: Mutex<(@Sendable (ParsedLine) async -> Void)?>

    init(_ recording: RecordingInput) {
        self.recording = recording
        reaction = Mutex(nil)
    }

    func onPerformed(_ react: @escaping @Sendable (ParsedLine) async -> Void) {
        reaction.withLock { $0 = react }
    }

    func perform(
        _ line: ParsedLine, permit: ExecutionPermit, target: TargetProcess, frame: Frame?, table: ElementTable?,
        mode: RunMode, axOnly: Bool
    ) async -> ActionResult {
        let result = await recording.perform(
            line, permit: permit, target: target, frame: frame, table: table, mode: mode, axOnly: axOnly)
        if result.ok, let react = reaction.withLock({ $0 }) { await react(line) }
        return result
    }

    func releaseAll() async { await recording.releaseAll() }
    func stop() { recording.stop() }
    func resetStop() { recording.resetStop() }
}

/// Collects the engine's events with the clock time they arrived.
final class EventLog: Sendable {
    private let state = Mutex<[(at: Double, event: EngineEvent)]>([])
    private let task: Mutex<Task<Void, Never>?> = Mutex(nil)

    init(_ events: AsyncStream<EngineEvent>, clock: any SessionClock) {
        let t = Task { [weak self] in
            for await e in events { self?.state.withLock { $0.append((clock.now(), e)) } }
        }
        task.withLock { $0 = t }
    }

    var all: [(at: Double, event: EngineEvent)] { state.withLock { $0 } }
    var states: [TaskState] {
        all.compactMap { if case .state(let s) = $0.event { s } else { nil } }
    }
    var notices: [Notice] {
        all.compactMap { if case .notice(let n) = $0.event { n } else { nil } }
    }
    var steps: [StepUpdate] {
        all.compactMap { if case .step(let s) = $0.event { s } else { nil } }
    }
    var said: [String] {
        all.compactMap { if case .say(let s) = $0.event { s } else { nil } }
    }
    var finished: [(at: Double, outcome: TaskOutcome)] {
        all.compactMap { if case .finished(let o) = $0.event { ($0.at, o) } else { nil } }
    }
}

extension FakePlannerError: PlannerFailureReporting {
    public var plannerFailure: PlannerFailure { .network }
}

/// A quota error as a provider would report it.
struct QuotaError: PlannerFailureReporting {
    var plannerFailure: PlannerFailure { .quota }
}

struct SignInError: PlannerFailureReporting {
    var plannerFailure: PlannerFailure { .fatal }
}

/// One engine wired to fakes: a manual clock, a fake screen feeding a frame
/// store, a scripted planner, the real safety gate and runner, recording input.
struct Harness {
    static let finder = AppRef(name: "Finder", bundleID: "com.apple.finder", pid: 100)

    let clock = TestClock()
    let screen: FakeScreen
    let frames: FrameStore
    let elements: ElementFeed
    let recording: RecordingInput
    let input: ReactingInput
    let planner: any Planner
    let gate: SafetyGate
    let users: ScriptedUsers
    let judge: EngineJudge?
    let probe: FakeProbe
    let runner: CommandRunner
    let engine: TaskEngine
    let log: EventLog

    /// `earlyDone`: keep the early completion check on. Most tests turn it
    /// off, because a judge that always says "done" would end them early.
    init(
        planner makePlanner: (any SessionClock) -> any Planner, judge: EngineJudge? = nil,
        users: ScriptedUsers = ScriptedUsers(), inputDuration: Double = 0, limits: EngineLimits = EngineLimits(),
        front: AppRef? = Harness.finder, earlyDone: Bool = false, stopSwitch: StopSwitch? = nil,
        trustsDone: Bool = false
    ) async throws {
        screen = FakeScreen(clock: clock)
        frames = FrameStore(clock: clock)
        elements = ElementFeed(clock: clock)
        recording = RecordingInput(clock: clock, duration: inputDuration)
        input = ReactingInput(recording)
        planner = makePlanner(clock)
        gate = SafetyGate(judge: judge, clock: clock)
        judge?.clock.withLock { [clock] in $0 = clock }
        self.users = users
        self.judge = judge
        probe = FakeProbe(front: front)
        runner = CommandRunner(
            gate: gate, input: input, userGate: users, clock: clock, frames: frames, probe: probe)
        var limits = limits
        if !earlyDone { limits.earlyDoneMaxLatency = 0 }
        engine = TaskEngine(
            EngineDependencies(
                planner: planner, judge: judge, runner: runner, userGate: users, frames: frames, elements: elements,
                probe: probe, clock: clock, stopSwitch: stopSwitch, trustsDone: trustsDone),
            limits: limits)
        log = EventLog(engine.events, clock: clock)
        try await screen.start(.display(id: nil))
        await frames.attach(screen)
        await Harness.warmUp()
    }

    /// A harness around a `FakePlanner` with these replies.
    init(
        _ replies: [FakeReply], judge: EngineJudge? = nil, users: ScriptedUsers = ScriptedUsers(),
        inputDuration: Double = 0, limits: EngineLimits = EngineLimits(), front: AppRef? = Harness.finder,
        earlyDone: Bool = false, stopSwitch: StopSwitch? = nil, trustsDone: Bool = false
    ) async throws {
        try await self.init(
            planner: { FakePlanner(replies, clock: $0) }, judge: judge, users: users, inputDuration: inputDuration,
            limits: limits, front: front, earlyDone: earlyDone, stopSwitch: stopSwitch, trustsDone: trustsDone)
    }

    var fake: FakePlanner { planner as! FakePlanner }

    /// Shows a frame (and its element table) and waits until the store has it.
    @discardableResult
    func show(
        changed: PixelRect? = PixelRect(x: 0, y: 0, width: 1280, height: 800), front: AppRef? = Harness.finder,
        windows: Int = 1, elements items: [UIElementInfo]? = nil
    ) async -> Frame {
        let seq = await (frames.latest?.seq ?? 0) + 1
        if let items {
            await elements.put(
                ElementTable(
                    id: "t\(seq)", frameSeq: seq, items: Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) }),
                    truncated: false, width: screen.width, height: screen.height))
        }
        let frame = screen.sendFrame(changed: changed, frontApp: front, windowCount: windows)!
        for _ in 0..<10_000 {
            if await frames.latest?.seq == frame.seq { break }
            await Task.yield()
        }
        return frame
    }

    /// A small change, for an action that did something visible.
    static let small = PixelRect(x: 90, y: 190, width: 40, height: 30)

    func start(_ text: String, mode: RunMode = .background) async {
        let ok = await engine.start(TaskRequest(text, mode: mode))
        #expect(ok)
    }

    /// Advances the clock in small steps until `condition` holds or
    /// `seconds` of clock time passed. Between steps the loop also lets a
    /// little real time pass, so work that takes real time (the safety
    /// rules build their patterns on first use) is not overtaken by the
    /// clock.
    @discardableResult
    func drive(upTo seconds: Double = 120, step: Double = 0.05, until condition: () async -> Bool) async -> Bool {
        var t = 0.0
        while t < seconds {
            if await condition() { return true }
            await clock.advance(by: step, step: step)
            try? await Task.sleep(nanoseconds: 100_000)
            t += step
        }
        return await condition()
    }

    private static let warmed = Mutex(false)

    /// Builds the safety rules' patterns once, before the clock is driven.
    static func warmUp() async {
        guard warmed.withLock({ w in defer { w = true }; return !w }) else { return }
        let gate = SafetyGate(judge: nil, clock: TestClock())
        let table = ElementTable(id: "w", frameSeq: 1, items: [1: el(1, "AXButton", title: "Send")], truncated: false)
        for text in ["press #1", "type \"x\"", "press return", "click 10 10", "open \"https://example.com\""] {
            if let line = CommandParser.parse(text, width: 100, height: 100, elements: table)?.parsed {
                _ = await gate.assess(line, context: PolicyContext(table: table))
            }
        }
    }

    /// Drives until the task ended; returns how.
    func finish(upTo seconds: Double = 600) async -> EngineEnd? {
        await drive(upTo: seconds) { await engine.lastEnd != nil }
        return await engine.lastEnd
    }

    func state() async -> TaskState { await engine.state }

    /// The context text of every request.
    var contexts: [String] { requests.map(\.context) }

    /// The context of request `i`; "" when there was none.
    func context(_ i: Int) -> String {
        let all = requests
        return i < all.count ? all[i].context : ""
    }

    /// The frame sequence number request `i` was planned on.
    func frameSeq(_ i: Int) -> UInt32? {
        let all = requests
        return i < all.count ? all[i].frame?.seq : nil
    }

    var requests: [PlanRequest] {
        if let p = planner as? FakePlanner { return p.requests }
        if let p = planner as? ResendingPlanner { return p.requests }
        return []
    }
}

func el(
    _ id: Int, _ role: String, title: String? = nil, label: String? = nil, x: Int = 100, y: Int = 100,
    dialog: String? = nil, layer: Layer? = nil
) -> UIElementInfo {
    UIElementInfo(
        id: id, role: role, title: title, label: label, dialog: dialog, layer: layer,
        rect: PixelRect(x: x, y: y, width: 80, height: 24))
}

/// A planner whose transport resends: the reply is delivered in positioned
/// pieces, some twice, then the connection restarts and the whole reply
/// comes again from offset 0 (as a reconnect would).
final class ResendingPlanner: PositionedPlanner {
    let info = ModelInfo.fake
    private let state = Mutex<(replies: [[StreamDelta]], requests: [PlanRequest])>(([], []))

    init(_ replies: [[StreamDelta]]) { state.withLock { $0.replies = replies } }

    var requests: [PlanRequest] { state.withLock { $0.requests } }

    func stream(_ request: PlanRequest) -> AsyncThrowingStream<PlanEvent, any Error> {
        AsyncThrowingStream { $0.finish(throwing: FakePlannerError.noReplyLeft) }
    }

    func positionedStream(_ request: PlanRequest) -> AsyncThrowingStream<PositionedPlanEvent, any Error> {
        let deltas = state.withLock { s -> [StreamDelta]? in
            s.requests.append(request)
            return s.replies.isEmpty ? nil : s.replies.removeFirst()
        }
        return AsyncThrowingStream { c in
            guard let deltas else {
                c.finish(throwing: FakePlannerError.noReplyLeft)
                return
            }
            for d in deltas { c.yield(.delta(d)) }
            c.yield(.finished)
            c.finish()
        }
    }
}
