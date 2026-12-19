import Foundation
import Synchronization
import TestSupport

@testable import AppCore

/// A value behind a lock that closures and tasks can share.
final class Guarded<T>: @unchecked Sendable {
    // @unchecked: `value` is only touched under `lock`.
    private let lock = NSLock()
    private var value: T

    init(_ value: T) { self.value = value }

    func withLock<R>(_ body: (inout T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

/// Input that records who each permit was issued for, then hands the call
/// to a recording backend.
final class OriginInput: InputBackend {
    let recording: RecordingInput
    private let origins = Mutex<[RequestOrigin]>([])

    init(_ recording: RecordingInput) { self.recording = recording }

    var permitOrigins: [RequestOrigin] { origins.withLock { $0 } }

    func perform(
        _ line: ParsedLine, permit: ExecutionPermit, target: TargetProcess, frame: Frame?, table: ElementTable?,
        mode: RunMode, axOnly: Bool
    ) async -> ActionResult {
        origins.withLock { $0.append(permit.origin) }
        return await recording.perform(
            line, permit: permit, target: target, frame: frame, table: table, mode: mode, axOnly: axOnly)
    }

    func releaseAll() async { await recording.releaseAll() }
    func stop() { recording.stop() }
    func resetStop() { recording.resetStop() }
}

/// Finds a place on the frame without any model: a scripted answer, and a
/// count of how often it was asked.
final class FakeGrounder: LiveGrounder {
    private let state = Mutex<(answer: FramePoint?, asked: [String])>((nil, []))

    init(_ answer: FramePoint?) { state.withLock { $0.answer = answer } }

    var asked: [String] { state.withLock { $0.asked } }

    func locate(_ description: String, in frame: Frame) async throws -> FramePoint? {
        state.withLock { s in
            s.asked.append(description)
            return s.answer
        }
    }
}

final class FakeChecker: LiveChecker {
    private let state = Mutex<(p: Double, frames: [UInt32])>((0.8, []))

    init(_ p: Double) { state.withLock { $0.p = p } }

    var framesSeen: [UInt32] { state.withLock { $0.frames } }

    func check(_ question: String, frame: Frame) async throws -> Double {
        state.withLock { s in
            s.frames.append(frame.seq)
            return s.p
        }
    }
}

/// A task runner the test finishes by hand.
final class FakeTasks: LiveTasks {
    struct State {
        var delegated: [String] = []
        var running = false
        var finish: CheckedContinuation<TaskOutcome, Never>?
        var stops = 0
    }

    let state = Guarded(State())

    var delegated: [String] { state.withLock { $0.delegated } }

    func delegate(_ text: String) async -> LiveTaskStart {
        state.withLock {
            $0.delegated.append(text)
            $0.running = true
        }
        return .started(finished: { [state] in
            await withCheckedContinuation { c in state.withLock { $0.finish = c } }
        })
    }

    /// Ends the delegated task once its watcher waits for it.
    func end(_ outcome: TaskOutcome) async -> Bool {
        guard await realTimeUntil({ self.state.withLock { $0.finish != nil } }) else { return false }
        let c = state.withLock { s -> CheckedContinuation<TaskOutcome, Never>? in
            s.running = false
            defer { s.finish = nil }
            return s.finish
        }
        c?.resume(returning: outcome)
        return true
    }

    func add(_ text: String) async -> Bool { true }
    func status() async -> [String] { [] }
    func stop() async { state.withLock { $0.stops += 1 } }
    func isRunning() async -> Bool { state.withLock { $0.running } }
}

/// The app's engine with fakes behind it: a manual clock, frames and
/// element tables fed by hand, a recording input backend, the real safety
/// gate and command runner, and the island's real `UserGate`, answered by
/// the test as the user would.
final class LiveRig: @unchecked Sendable {
    static let app = AppRef(name: "Safari", bundleID: "com.apple.Safari", pid: 321)

    let clock = TestClock()
    let recording: RecordingInput
    let input: OriginInput
    let frames: FrameStore
    let elements: ElementFeed
    let probe = FakeProbe(front: LiveRig.app)
    let users = IslandUserGate()
    let stopSwitch = StopSwitch()
    let runner: CommandRunner
    let wiring: AgentWiring
    let toolbox: LiveToolbox
    let judge = EngineJudge()
    private let collected = Guarded<[EngineEvent]>([])
    private let modeState: Guarded<RunMode>
    private var seq: UInt32 = 0

    init(
        mode: RunMode = .background, grounder: (any LiveGrounder)? = nil, checker: (any LiveChecker)? = nil,
        tasks: (any LiveTasks)? = nil, options: LiveToolbox.Options = LiveRig.quick
    ) {
        recording = RecordingInput(clock: clock)
        input = OriginInput(recording)
        frames = FrameStore(clock: clock)
        elements = ElementFeed(clock: clock)
        modeState = Guarded(mode)
        let gate = SafetyGate(judge: judge, clock: clock)
        runner = CommandRunner(
            gate: gate, input: input, userGate: users, clock: clock, frames: frames, probe: probe,
            stopSwitch: stopSwitch)
        wiring = AgentWiring(
            clock: clock, screen: FakeScreen(clock: clock), frames: frames, elements: elements, probe: probe,
            gate: gate, runner: runner, userGate: users, stopSwitch: stopSwitch)
        let modeRef = modeState
        toolbox = LiveToolbox(
            wiring: wiring, mode: { modeRef.withLock { $0 } }, grounder: grounder, checker: checker, tasks: tasks,
            options: options)
        let events = toolbox.events
        let collected = self.collected
        Task {
            for await e in events { collected.withLock { $0.append(e) } }
        }
    }

    /// No waiting anywhere: targets are looked up once.
    static let quick = LiveToolbox.Options(
        resolver: TargetResolver.Options(wait: 0, tableWait: 0, grounderTimeout: 5), findWait: 0, settle: 0,
        checkWait: 0, checkTimeout: 5)

    func setMode(_ m: RunMode) { modeState.withLock { $0 = m } }

    var events: [EngineEvent] { collected.withLock { $0 } }
    var confirms: [ConfirmRequest] { events.compactMap { if case .confirm(let r) = $0 { r } else { nil } } }
    var steps: [StepUpdate] { events.compactMap { if case .step(let s) = $0 { s } else { nil } } }
    var drawn: [String] { events.compactMap { if case .draw(let d) = $0 { d.line } else { nil } } }
    var said: [String] { events.compactMap { if case .say(let s) = $0 { s } else { nil } } }

    /// Canonical text of the lines the backend performed.
    var performed: [String] { recording.performedLines }

    /// A new frame of the app with `table` as its element table (same ids,
    /// a fresh table id unless `tableID` is given).
    @discardableResult
    func show(_ table: ElementTable, tableID: String? = nil) async -> Frame {
        seq += 1
        let frame = FakeScreen.frame(seq: seq, capturedAt: clock.now(), frontApp: Self.app)
        await frames.ingest(.frame(frame))
        await elements.put(
            ElementTable(
                id: tableID ?? "\(table.id)#\(seq)", frameSeq: seq, items: table.items, truncated: false,
                width: frame.width, height: frame.height))
        return frame
    }

    func act(_ lines: [String], id: String = UUID().uuidString) async -> JSONValue {
        await toolbox.handle(ToolCall(id: id, name: LiveTools.act, arguments: .object(["lines": .array(lines.map(JSONValue.string))])))
    }

    func call(_ name: String, _ args: [String: JSONValue]) async -> JSONValue {
        await toolbox.handle(ToolCall(id: UUID().uuidString, name: name, arguments: .object(args)))
    }

    /// Answers the `count`-th confirmation as the user, in the island.
    @discardableResult
    func answer(_ answer: ConfirmAnswer, count: Int = 1) async -> ConfirmRequest? {
        guard await realTimeUntil({ self.confirms.count >= count && self.users.waitingCount > 0 }) else { return nil }
        let request = confirms[count - 1]
        users.resolve(request.id, answer)
        return request
    }

    /// Lets the field with `number` in `table` have the keyboard focus.
    func focus(_ table: ElementTable, _ number: Int) {
        let e = table[number]!
        probe.set { $0.focus = FocusInfo(element: RuleElement(e)) }
    }
}

extension JSONValue {
    subscript(_ key: String) -> JSONValue? { objectValue?[key] }

    var bool: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    var text: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    var list: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }
}
