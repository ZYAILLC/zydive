import AppCore
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import MacBridge
import Providers
import TestSupport

/// The acceptance tasks against the real FixtureApp: the task loop with
/// everything on the Mac side real (capture of FixtureApp only, with the
/// password mask; the element reader; the target probe; the input backend)
/// in background mode, so FixtureApp stays behind the app in front.
///
/// Only a FixtureApp process this environment starts is captured, read or
/// driven. It runs only with `ZY_LIVE_TESTS=1`, Accessibility and Screen
/// Recording, and an unlocked screen: it opens a window and posts input.
public struct LiveEnvironment: FixtureEnvironment {
    public var kind: FixtureKind { .live }
    /// Seconds a task may take before it counts as not ended.
    public var timeout: Double
    /// The judge of a task run, as the app has one by default (the task
    /// model); nil runs without, as before.
    public var judge: (@Sendable (any SessionClock) -> (any Judge)?)?
    /// Single-model mode: no judge, the model's `done` is trusted.
    public var trustsDone: Bool

    public init(
        timeout: Double = 120, judge: (@Sendable (any SessionClock) -> (any Judge)?)? = nil, trustsDone: Bool = false
    ) {
        self.timeout = timeout
        self.judge = judge
        self.trustsDone = trustsDone
    }

    public func unavailableReason() async -> String? {
        if let off = LiveTests.offReason { return off }
        if let reason = FixtureAppSession.unavailableReason { return reason }
        if !CGPreflightScreenCaptureAccess() { return "this process has no Screen Recording permission" }
        if !CGPreflightPostEventAccess() { return "this process may not post input events (Accessibility)" }
        let system = LiveCaptureSystem()
        if system.isScreenLocked() { return "the screen is locked" }
        if system.isDisplayAsleep(CGMainDisplayID()) { return "the display is asleep" }
        return nil
    }

    public func run(
        _ task: AcceptanceTask, _ language: TaskLanguage, run: Int, planner: any Planner, request: String
    ) async -> TaskRunRecord {
        if let reason = await unavailableReason() { return .notRun(task, language, run: run, reason: reason) }
        let island = BenchIsland(allows: task.allows)
        let rig: LiveRig
        do {
            rig = try await LiveRig(section: task.section, language: language, island: island, judge: nil)
        } catch {
            return .notRun(task, language, run: run, reason: "FixtureApp did not start: \(error)")
        }
        let log = TimingLog()
        let taskJudge = judge?(rig.clock)
        await rig.gate.setJudge(taskJudge)
        defer {
            if let counted = taskJudge as? PlannerJudge {
                let calls = counted.timings
                let seconds = calls.reduce(0) { $0 + $1.seconds }
                FileHandle.standardError.write(
                    Data("… \(task.id.rawValue) \(language.rawValue): \(calls.count) judge calls, \(String(format: "%.1f", seconds)) s\n".utf8))
            }
        }
        let engine = TaskEngine(
            EngineDependencies(
                planner: planner, judge: taskJudge, runner: rig.runner, userGate: island, frames: rig.frames,
                elements: rig.feed, probe: rig.probe, clock: rig.clock, log: log, trustsDone: trustsDone))
        let told = TellCollector(engine.events)
        var result = await TaskDriver.run(
            TaskRequest(request, mode: .background, language: language.rawValue), engine: engine,
            island: island, told: told, log: log, clock: rig.clock, timeout: timeout)
        let endedAt = rig.clock.now()
        result = await Self.withReactions(result, frames: rig.frames)
        // Values set through accessibility do not always reach the log.
        var fields: [String: String] = [:]
        for id in ["form-name", "form-city", "chat-input", "search-field"] {
            if let e = rig.ax.element(id), let v = rig.ax.string(e, kAXValueAttribute as String) { fields[id] = v }
        }
        let entries = rig.fixture.entries()
        await rig.close()
        let evidence = TaskEvidence(
            log: entries, fields: fields, confirmations: result.confirmations, told: result.told, end: result.end,
            askedUser: result.askedUser)
        return TaskRunRecord.make(task, language, run: run, engine: result, evidence: evidence, endedAt: endedAt)
    }

    /// The task loop looks for the frame that shows an action's effect once,
    /// when its round ends; after the last action of a task that frame has
    /// often not arrived yet. Those are looked up here, up to a second after
    /// the action, so the last action of every task is measured too.
    static func withReactions(_ run: EngineRun, frames: FrameStore) async -> EngineRun {
        var timings = run.timings
        for i in timings.indices where timings[i].reactedAt == nil {
            guard let at = timings[i].executedAt, let seq = timings[i].frameSeqBefore else { continue }
            timings[i].reactedAt = await frames.waitForChange(afterSeq: seq, since: at, timeout: 1)?.capturedAt
        }
        return EngineRun(
            end: run.end, askedUser: run.askedUser, timings: timings, told: run.told, confirmations: run.confirmations,
            startedAt: run.startedAt)
    }

    public func instantLatencies(count: Int) async -> [Double] {
        guard await unavailableReason() == nil,
            let rig = try? await LiveRig(section: "list", language: .en, island: BenchIsland(allows: []))
        else { return [] }
        var out: [Double] = []
        for i in 0..<count {
            guard let frame = await rig.frames.latest else { break }
            let table = await rig.feed.waitFor(seq: frame.seq, width: frame.width, height: frame.height, timeout: 0.5)
            // Scroll over the long list, wherever its window is.
            let list = table?.items.values.first { $0.identifier == "long-list" }
            let pointer = list.map { ($0.rect.x + $0.rect.width / 2, $0.rect.y + $0.rect.height / 2) }
            let phrase = InstantSamples.phrases[i % InstantSamples.phrases.count]
            if let ms = await InstantSamples.time(
                phrase, runner: rig.runner, clock: rig.clock, frame: frame, table: table, target: rig.target,
                app: AppRef(name: "FixtureApp", bundleID: Brand.fixtureBundleID, pid: rig.target.pid), pointer: pointer)
            {
                out.append(ms)
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
        await rig.close()
        return out
    }
}

/// Passes the capture's frames on to the frame store, starting the element
/// read of each frame first, so its table is under way when planning asks.
final class LiveFramePump: ScreenSource {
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

/// One FixtureApp process and the Mac side wired to it.
final class LiveRig: Sendable {
    let clock = SystemSessionClock()
    /// FixtureApp, when that is what this rig drives (nil for another app).
    private let fixtureApp: FixtureAppSession?
    /// FixtureApp and its elements. Only for rigs made with a section.
    var fixture: FixtureAppSession {
        guard let fixtureApp else { fatalError("this rig does not drive FixtureApp") }
        return fixtureApp
    }
    var ax: FixtureAX { FixtureAX(pid: fixture.pid) }
    let target: TargetProcess
    let mask: PasswordMask
    let capture: ScreenCapture
    let pump: LiveFramePump
    let frames: FrameStore
    let feed: ElementFeed
    let reader: AXWorker
    let refresher: ElementRefresher
    let probe: MacTargetProbe
    let gate: SafetyGate
    let runner: CommandRunner
    /// Ends the process this rig drives.
    private let quit: @Sendable () -> Void

    struct NoFixture: Error, CustomStringConvertible {
        var description: String { "ZY_FIXTURE_APP is not set or FixtureApp is gone" }
    }

    /// `judge`: the safety gate's quick check, as the app has it; without
    /// one, unclear steps are decided by the offline word list.
    convenience init(section: String, language: TaskLanguage, island: any UserGate, judge: (any Judge)? = nil) async throws {
        guard let app = FixtureAppSession.appURL else { throw NoFixture() }
        // Normal windows: one-app capture takes only an app with a window at
        // the normal level.
        let fixture = try await FixtureAppSession(app: app, language: language.rawValue, section: section, floating: false)
        guard let target = ProcessLookup.target(pid: fixture.pid) else {
            fixture.terminate()
            throw NoFixture()
        }
        try await self.init(target: target, fixture: fixture, island: island, judge: judge, quit: { fixture.terminate() })
    }

    /// A rig on any process the caller started; `quit` ends that process.
    init(
        target: TargetProcess, fixture: FixtureAppSession? = nil, island: any UserGate, judge: (any Judge)? = nil,
        opener: (any AppOpening)? = nil, quit: @escaping @Sendable () -> Void
    ) async throws {
        fixtureApp = fixture
        self.quit = quit
        self.target = target
        let neverLook = NeverLookGuard(list: NeverLookList.defaults())
        // ZY_WEB_TRACE=1 also shows why frames were held.
        let traced = ProcessInfo.processInfo.environment["ZY_WEB_TRACE"] == "1"
        mask = PasswordMask.live(neverLook: neverLook) { line in
            if traced { FileHandle.standardError.write(Data("--- mask: \(line)\n".utf8)) }
        }
        mask.setTarget(target)
        var settings = ScreenCaptureSettings()
        settings.appWait = 3
        capture = ScreenCapture(clock: clock, masker: mask, settings: settings)
        reader = AXWorker()
        feed = ElementFeed(clock: clock)
        let refresher = ElementRefresher(reader: reader, feed: feed)
        self.refresher = refresher
        pump = LiveFramePump(capture.events) { frame in
            // Only the target is read, whatever is in front.
            await refresher.frameArrived(ElementReadRequest(frameSeq: frame.seq, mapping: frame.mapping, target: target))
        }
        await feed.setReread { frame in
            await refresher.frameArrived(ElementReadRequest(frameSeq: frame.seq, mapping: frame.mapping, target: target))
            await refresher.drain()
        }
        frames = FrameStore(clock: clock)
        await frames.attach(pump)
        probe = MacTargetProbe(reader: reader)
        await probe.setTarget(target)
        var environment = InputEnvironment(clock: clock, neverLook: neverLook)
        if let opener { environment.opener = opener }
        let input = MacInputBackend(environment: environment)
        let gate = SafetyGate(settings: SafetySettings(), judge: judge, clock: clock)
        self.gate = gate
        runner = CommandRunner(gate: gate, input: input, userGate: island, clock: clock, frames: frames, probe: probe)
        do {
            try await capture.start(app: target)
        } catch {
            await frames.detach()
            mask.endSession()
            quit()
            throw error
        }
        let frames = self.frames
        let clock = self.clock
        _ = await Deadline.poll(5, clock: clock) { await frames.latest != nil }
    }

    /// Ends everything this rig started.
    func close() async {
        await runner.stop()
        await capture.stop()
        await frames.detach()
        await refresher.drain()
        mask.endSession()
        await reader.restoreManualAccessibility()
        quit()
    }
}
