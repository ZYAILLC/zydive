import AppCore
import Foundation
import Synchronization

/// Frames of the simulated app: placeholder bytes, never a picture of any
/// screen. A frame goes out after each change the simulated app reports.
final class SimScreen: ScreenSource {
    let events: AsyncStream<ScreenEvent>
    private let sink: AsyncStream<ScreenEvent>.Continuation
    private let clock: any SessionClock
    private let seq = Mutex<UInt32>(0)

    init(clock: any SessionClock) {
        (events, sink) = AsyncStream<ScreenEvent>.makeStream(bufferingPolicy: .unbounded)
        self.clock = clock
    }

    func start(_ scope: ShareScope) async throws {}
    func stop() async { sink.finish() }

    /// Puts the table for the next frame into `feed`, then sends the frame.
    @discardableResult
    func publish(_ fixture: SimFixture, feed: ElementFeed, changed: PixelRect?) async -> Frame {
        let next = seq.withLock { s -> UInt32 in
            s += 1
            return s
        }
        await feed.put(fixture.table(seq: next))
        let display = DisplayGeometry(
            id: 1, x: 0, y: 0, widthPt: Double(SimFixture.width), heightPt: Double(SimFixture.height), scale: 1)
        let frame = Frame(
            seq: next, jpeg: Data("sim-frame \(next)".utf8), width: SimFixture.width, height: SimFixture.height,
            capturedAt: clock.now(), mapping: Mapping(shotW: SimFixture.width, shotH: SimFixture.height, display: display),
            changed: changed, windowCount: 2, frontApp: fixture.app)
        sink.yield(.frame(frame))
        return frame
    }
}

/// The input backend of the simulated app: redeems each permit like the
/// real backend, then applies the command to `SimFixture` instead of
/// posting events, and has a frame sent for the change.
final class SimInput: InputBackend {
    private let fixture: SimFixture
    private let clock: any SessionClock
    private let changed: @Sendable (PixelRect) async -> Void
    private let stopped = Mutex(false)

    init(fixture: SimFixture, clock: any SessionClock, changed: @escaping @Sendable (PixelRect) async -> Void) {
        self.fixture = fixture
        self.clock = clock
        self.changed = changed
    }

    func perform(
        _ line: ParsedLine, permit: ExecutionPermit, target: TargetProcess, frame: Frame?, table: ElementTable?,
        mode: RunMode, axOnly: Bool
    ) async -> ActionResult {
        do {
            try permit.redeem(for: line, target: target, mode: mode)
        } catch {
            return .failure(error.failureCode, detail: "permit rejected")
        }
        if stopped.withLock({ $0 }) { return .failure(.cancelled, detail: "stopped") }
        guard target.pid == fixture.target.pid else { return .failure(.targetGone, detail: "not the simulated app") }

        func control(_ ref: ElementRef) -> String? {
            guard table?.id == ref.table, let id = table?[ref.number]?.identifier, fixture.control(id) != nil else {
                return nil
            }
            return id
        }
        var via = Via.accessibility
        let effect: SimFixture.Effect
        switch line.command {
        case .pressElement(let ref):
            guard let id = control(ref) else { return .failure(.notFound, detail: "element not on screen") }
            effect = fixture.press(id)
        case .typeElement(let ref, let text):
            guard let id = control(ref) else { return .failure(.notFound, detail: "element not on screen") }
            effect = fixture.setValue(id, text)
        case .focusElement(let ref):
            guard let id = control(ref) else { return .failure(.notFound, detail: "element not on screen") }
            effect = fixture.focus(id)
        case .type(let text):
            via = .events
            effect = fixture.type(text)
        case .press(let keys):
            via = .events
            effect = keys == ["return"] ? fixture.pressReturn() : .none
        case .click(let x, let y, _, _), .double(let x, let y):
            via = .events
            if let c = fixture.control(atX: x, y: y) { effect = fixture.press(c.identifier) } else { effect = .none }
        case .open, .drag, .copy:
            return .failure(.unsupported, detail: "the simulated app does not do this")
        default:
            via = .events
            effect = .none
        }
        let posted = clock.now()
        if case .changed(let rect) = effect { await changed(rect) }
        return ActionResult(ok: true, via: via, postedAt: posted)
    }

    func releaseAll() async {}
    func stop() { stopped.withLock { $0 = true } }
    func resetStop() { stopped.withLock { $0 = false } }
}

/// Live facts about the simulated app for the command runner's checks.
struct SimProbe: TargetProbe {
    let fixture: SimFixture

    func frontApp() async -> AppRef? { fixture.app }
    func activate(_ app: AppExpectation) async -> Bool { app.matches(fixture.app) }
    func process(for app: AppRef) async -> TargetProcess? { app.pid == fixture.app.pid ? fixture.target : nil }
    func secureInput() async -> Bool { false }

    func focus() async -> FocusInfo? {
        fixture.focused.map { FocusInfo(element: Self.rule($0), inWebArea: false) }
    }

    func element(atX x: Int, y: Int, frame: Frame) async -> PointHit? {
        fixture.control(atX: x, y: y).map { PointHit(x: x, y: y, element: Self.rule($0), rect: $0.rect, inWebArea: false) }
    }

    func reread(_ element: UIElementInfo, in table: ElementTable) async -> ElementRecheck {
        guard let id = element.identifier, let c = fixture.control(id) else { return .gone }
        return .found(
            UIElementInfo(
                id: element.id, role: c.role, title: c.title, placeholder: c.placeholder, identifier: c.identifier,
                value: c.value, dialog: c.dialog, layer: c.layer, rect: c.rect))
    }

    func webArea(of table: ElementTable) async -> [Int: Bool] {
        Dictionary(uniqueKeysWithValues: table.items.keys.map { ($0, false) })
    }

    static func rule(_ c: SimFixture.Control) -> RuleElement {
        RuleElement(
            role: c.role, title: c.title, placeholder: c.placeholder, identifier: c.identifier, dialog: c.dialog,
            layer: c.layer?.rawValue)
    }
}

/// The acceptance tasks against `SimFixture`, with the real task loop,
/// safety gate and command runner. Runs anywhere, any time: nothing leaves
/// the process.
public struct SimEnvironment: FixtureEnvironment {
    public var kind: FixtureKind { .simulated }
    /// Seconds a task may take before it counts as not ended.
    public var timeout: Double
    public var limits: EngineLimits

    public init(timeout: Double = 20, limits: EngineLimits = EngineLimits()) {
        self.timeout = timeout
        self.limits = limits
    }

    public func unavailableReason() async -> String? { nil }

    /// Everything wired for one simulated app.
    struct Rig {
        let clock = SystemSessionClock()
        let fixture: SimFixture
        let screen: SimScreen
        let frames: FrameStore
        let feed: ElementFeed
        let probe: SimProbe
        let input: SimInput
        let gate: SafetyGate
        let runner: CommandRunner

        init(section: String, language: TaskLanguage, island: any UserGate, limits: EngineLimits) async {
            let clock = self.clock
            fixture = SimFixture(section: section, language: language, clock: clock)
            screen = SimScreen(clock: clock)
            frames = FrameStore(clock: clock, limits: limits)
            feed = ElementFeed(clock: clock)
            probe = SimProbe(fixture: fixture)
            let (screen, fixture, feed) = (self.screen, self.fixture, self.feed)
            input = SimInput(fixture: fixture, clock: clock) { rect in
                await screen.publish(fixture, feed: feed, changed: rect)
            }
            gate = SafetyGate(settings: SafetySettings(), judge: nil, clock: clock)
            runner = CommandRunner(
                gate: gate, input: input, userGate: island, clock: clock, frames: frames, probe: probe, limits: limits)
            let frames = self.frames
            await frames.attach(screen)
            let first = await screen.publish(fixture, feed: feed, changed: SimFixture.mainArea)
            _ = await Deadline.poll(2, clock: clock) { await frames.latest?.seq == first.seq }
        }
    }

    public func run(
        _ task: AcceptanceTask, _ language: TaskLanguage, run: Int, planner: any Planner, request: String
    ) async -> TaskRunRecord {
        let island = BenchIsland(allows: task.allows)
        let rig = await Rig(section: task.section, language: language, island: island, limits: limits)
        let log = TimingLog()
        let engine = TaskEngine(
            EngineDependencies(
                planner: planner, judge: nil, runner: rig.runner, userGate: island, frames: rig.frames,
                elements: rig.feed, probe: rig.probe, clock: rig.clock, log: log),
            limits: limits)
        let told = TellCollector(engine.events)
        let result = await TaskDriver.run(
            TaskRequest(request, mode: .background, language: language.rawValue), engine: engine,
            island: island, told: told, log: log, clock: rig.clock, timeout: timeout)
        let endedAt = rig.clock.now()
        await rig.frames.detach()
        await rig.screen.stop()
        let evidence = TaskEvidence(
            log: rig.fixture.entries, fields: rig.fixture.fields, confirmations: result.confirmations,
            told: result.told, end: result.end, askedUser: result.askedUser)
        return TaskRunRecord.make(task, language, run: run, engine: result, evidence: evidence, endedAt: endedAt)
    }

    public func instantLatencies(count: Int) async -> [Double] {
        let rig = await Rig(section: "search", language: .en, island: BenchIsland(allows: []), limits: limits)
        defer { Task { await rig.frames.detach() } }
        var out: [Double] = []
        for i in 0..<count {
            guard let frame = await rig.frames.latest else { break }
            let table = await rig.feed.waitFor(seq: frame.seq, width: frame.width, height: frame.height, timeout: 0.2)
            let phrase = InstantSamples.phrases[i % InstantSamples.phrases.count]
            if let ms = await InstantSamples.time(
                phrase, runner: rig.runner, clock: rig.clock, frame: frame, table: table, target: rig.fixture.target,
                app: rig.fixture.app, pointer: (400, 300))
            {
                out.append(ms)
            }
        }
        return out
    }
}
