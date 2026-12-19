import Foundation

/// The parts every request shares: the screen, the frame and element
/// stores, the safety gate and the one command runner.
public struct AgentWiring: Sendable {
    public var clock: any SessionClock
    /// Started when a request may come (the text box opens, the talk key
    /// goes down, a task starts) and stopped when none is running: nothing
    /// is captured while idle.
    public var screen: any ScreenSource
    /// Fed by `screen` (the app attaches it once).
    public var frames: FrameStore
    public var elements: ElementFeed?
    public var probe: (any TargetProbe)?
    public var gate: SafetyGate
    /// The one exit for actions.
    public var runner: CommandRunner
    public var userGate: any UserGate
    public var stopSwitch: StopSwitch?
    public var log: (any EngineLog)?
    public var limits: EngineLimits

    public init(
        clock: any SessionClock, screen: any ScreenSource, frames: FrameStore, elements: ElementFeed?,
        probe: (any TargetProbe)?, gate: SafetyGate, runner: CommandRunner, userGate: any UserGate,
        stopSwitch: StopSwitch? = nil, log: (any EngineLog)? = nil, limits: EngineLimits = EngineLimits()
    ) {
        self.clock = clock
        self.screen = screen
        self.frames = frames
        self.elements = elements
        self.probe = probe
        self.gate = gate
        self.runner = runner
        self.userGate = userGate
        self.stopSwitch = stopSwitch
        self.log = log
        self.limits = limits
    }
}

/// One request from the user, with the settings it starts under.
public struct AgentRequest: Sendable {
    public var text: String
    public var mode: RunMode
    /// BCP 47 code of the language the user spoke or typed.
    public var language: String
    /// The text came from speech recognition.
    public var spoken: Bool
    public var safety: SafetySettings
    public var scope: ShareScope
    /// The task models, or why there are none. Only requests that go to the
    /// model need them; instant commands run without.
    public var models: Result<PlanningModels, ModelSetupProblem>
    /// Custom instructions, memory and app notes: context for the model only.
    public var personal: PersonalContext
    /// Who wrote the request: the user, or a routine the user saved and
    /// started by name.
    public var origin: RequestOrigin

    public init(
        _ text: String, mode: RunMode, language: String = "en", spoken: Bool = false,
        safety: SafetySettings = SafetySettings(), scope: ShareScope = .display(id: nil),
        models: Result<PlanningModels, ModelSetupProblem>, personal: PersonalContext = .none,
        origin: RequestOrigin = .user
    ) {
        self.text = text
        self.mode = mode
        self.language = language
        self.spoken = spoken
        self.safety = safety
        self.scope = scope
        self.models = models
        self.personal = personal
        self.origin = origin
    }
}

/// How a request was taken.
public enum AgentStart: Sendable {
    /// A task (instant or model) started; its events, ending with `finished`.
    case started(AsyncStream<EngineEvent>, RequestRoute)
    /// A task was running: the words went to it (stop, continue, or more to do).
    case toRunningTask
    /// The model cannot be used; nothing ran and nothing was sent.
    case setupProblem(ModelSetupProblem)
    /// A request that is not the user's (another AI tool's) came while a
    /// task runs: it never joins or stops that task, and nothing ran.
    case busy
}

/// Routes the user's requests and runs them: "stop" and instant commands
/// without a model, everything else on the task loop. Every action of
/// either goes through the one `CommandRunner`, so the same safety gate,
/// run mode checks and stop apply.
///
/// The screen is captured only while a request may come or a task runs;
/// `coolDown` stops it when nothing runs.
public actor AgentSession {
    public let wiring: AgentWiring
    /// Hears every event of every task, after the stream (reading aloud,
    /// the takeover watch's task state).
    private let onEvent: @Sendable (EngineEvent, RunMode) -> Void
    /// Where the user's pointer is in a frame's pixels (instant scrolls and clicks).
    private let pointer: @Sendable (Frame) -> (x: Int, y: Int)?
    /// Installed apps and folders for "open X".
    private let resolver: (any OpenNameResolver)?

    private var engine: TaskEngine?
    private var engineKey: String?
    private var enginePump: Task<Void, Never>?
    private var instant: Task<Void, Never>?
    /// Counts instant commands; only the latest may report or clear `instant`.
    private var instantID: UInt64 = 0
    private var sink: AsyncStream<EngineEvent>.Continuation?
    private var runningMode: RunMode?
    private var memory = InstantMemory()
    private var capturing = false
    private var lastScope: ShareScope = .display(id: nil)
    private var captureGeneration: UInt64 = 0
    private var screenOps: Task<String?, Never>?
    private var coolTask: Task<Void, Never>?
    /// A request is being taken (`start` has not returned yet).
    private var starting = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    /// The model choice last warmed, and when (`prewarm`).
    private var warmed: (key: String, at: Double)?
    /// Seconds before the same model choice is warmed again.
    public static let prewarmInterval = 60.0
    /// Seconds a frame may take to arrive for an instant command.
    public static let instantFrameWait = 1.5

    public init(
        _ wiring: AgentWiring, resolver: (any OpenNameResolver)? = nil,
        pointer: @escaping @Sendable (Frame) -> (x: Int, y: Int)? = { _ in nil },
        onEvent: @escaping @Sendable (EngineEvent, RunMode) -> Void = { _, _ in }
    ) {
        self.wiring = wiring
        self.resolver = resolver
        self.pointer = pointer
        self.onEvent = onEvent
    }

    /// A task (instant or model) is running.
    public var isRunning: Bool { runningMode != nil }
    public var isCapturing: Bool { capturing }
    /// The task loop the last model task ran on.
    public var currentEngine: TaskEngine? { engine }

    // MARK: capture

    /// Starts capturing `scope`. Already capturing the same scope, it goes
    /// on; capturing another one (the user narrowed what may be shared
    /// while capture was warm), the old capture stops and its frames are
    /// dropped before the new scope starts, so nothing outside the chosen
    /// scope is planned on. A pending `coolDown` is cancelled.
    public func warmUp(_ scope: ShareScope) async {
        coolTask?.cancel()
        coolTask = nil
        captureGeneration &+= 1
        let previous = lastScope
        lastScope = scope
        let screen = wiring.screen
        if capturing {
            guard scope != previous else { return }
            _ = await onScreen {
                await screen.stop()
                return nil
            }
            await wiring.frames.reset()
            // A newer request may have changed the scope again meanwhile;
            // the latest one starts (or already started) its own capture.
            guard lastScope == scope else { return }
        }
        capturing = true
        let failed = await onScreen {
            do {
                try await screen.start(scope)
                return nil
            } catch {
                return String(describing: type(of: error))
            }
        }
        // The frame store then reports no frames; the task ends with `no_frames`.
        if let failed { await wiring.log?.event("capture_start_failed", ["error": failed]) }
    }

    /// Opens the connection to the task model ahead of the request (the
    /// text box opened, the talk key went down), so the first request does
    /// not wait for DNS, TCP and TLS. Only planners that can warm a
    /// connection do; the request carries no user content and goes through
    /// the same consent checks as any other. The same choice is warmed at
    /// most once every `prewarmInterval` seconds. Returns at once; the
    /// warming runs on its own.
    public func prewarm(_ models: PlanningModels) {
        guard let planner = models.planner as? any ConnectionPrewarming else { return }
        let now = wiring.clock.now()
        if let w = warmed, w.key == models.key, now - w.at < Self.prewarmInterval { return }
        warmed = (models.key, now)
        Task.detached(priority: .utility) { await planner.prewarmConnection() }
    }

    /// Runs starts and stops of the screen one after the other, in the
    /// order this actor asked for them (the screen's own calls may hop
    /// executors and overtake each other).
    private func onScreen(_ op: @escaping @Sendable () async -> String?) async -> String? {
        let previous = screenOps
        let next = Task { () -> String? in
            _ = await previous?.value
            return await op()
        }
        screenOps = next
        return await next.value
    }

    /// Stops capturing after `seconds` unless a request comes first (at
    /// once for 0). Nothing is stopped while a task runs.
    public func coolDown(after seconds: Double = 0) {
        coolTask?.cancel()
        guard capturing, runningMode == nil else { return }
        let generation = captureGeneration
        let clock = wiring.clock
        coolTask = Task { [weak self] in
            if seconds > 0 {
                do { try await clock.sleep(seconds: seconds) } catch { return }
            }
            await self?.stopCapture(generation)
        }
    }

    /// Stops capturing unless a request came since `generation`. Calls to
    /// the screen are made in order from this actor, so a stop never lands
    /// after the start of a newer request.
    private func stopCapture(_ generation: UInt64) async {
        guard generation == captureGeneration, capturing, runningMode == nil else { return }
        capturing = false
        // Queued before any newer start, so it never stops a newer request's capture.
        let screen = wiring.screen
        _ = await onScreen {
            await screen.stop()
            return nil
        }
        if generation == captureGeneration, !capturing { await wiring.frames.reset() }
    }

    // MARK: requests

    /// Takes one request. Requests are taken one at a time: starting one
    /// suspends several times (capture, the gate, the task loop) before it
    /// counts as running, and a request that arrives meanwhile waits for
    /// that, then goes to the running task like any later words. Two
    /// requests can never both start a task.
    public func start(_ request: AgentRequest) async -> AgentStart {
        while starting {
            await withCheckedContinuation { startWaiters.append($0) }
        }
        starting = true
        defer {
            starting = false
            let waiting = startWaiters
            startWaiters = []
            for w in waiting { w.resume() }
        }
        return await take(request)
    }

    private func take(_ request: AgentRequest) async -> AgentStart {
        // Another AI tool's words are never more words for the user's task,
        // and never stop it.
        if request.origin.isExternal, runningMode != nil || instant != nil { return .busy }
        if let engine, runningMode != nil, instant == nil {
            // More words while the task loop runs: stop, continue or a follow-up.
            await engine.say(request.text)
            return .toRunningTask
        }
        if instant != nil {
            await stop()
            // The stopped command may still be winding down: it reports
            // nothing more, so its end cannot end the request starting now.
            instantID &+= 1
            instant = nil
            // Its stream ends here, as stopped. Capture stays on for the
            // request starting now.
            if runningMode != nil {
                deliver(.finished(TaskOutcome(state: .stopped, summary: nil, failure: .cancelled)), coolDown: false)
            }
        }
        let context = InstantContext(
            lastScroll: memory.lastScroll, now: wiring.clock.now(), app: await frontApp(), resolver: resolver,
            spoken: request.spoken)
        let route = RequestRouter.route(request.text, mode: request.mode, context: context)
        switch route {
        case .stop:
            await stop()
            let (stream, sink) = AsyncStream<EngineEvent>.makeStream()
            sink.yield(.finished(TaskOutcome(state: .stopped, summary: nil, failure: nil)))
            sink.finish()
            return .started(stream, route)
        case .instant(let intent):
            await wiring.gate.update(settings: request.safety)
            await warmUp(request.scope)
            let stream = begin(mode: request.mode)
            instantID &+= 1
            let id = instantID
            instant = Task { [weak self] in await self?.runInstant(intent, request: request, id: id) }
            return .started(stream, route)
        case .model:
            let models: PlanningModels
            switch request.models {
            case .success(let m): models = m
            case .failure(let problem): return .setupProblem(problem)
            }
            await wiring.gate.update(settings: request.safety)
            await wiring.gate.setJudge(models.judge)
            await warmUp(request.scope)
            let engine = await engine(for: models)
            let stream = begin(mode: request.mode)
            let ok = await engine.start(
                TaskRequest(
                    request.text, mode: request.mode, origin: request.origin, language: request.language,
                    preferences: request.personal.preferences, appNotes: request.personal.notes))
            if !ok { finish(TaskOutcome(state: .failed, summary: nil, failure: nil)) }
            return .started(stream, route)
        }
    }

    /// Words the user said while a task runs (the voice path, which does not
    /// start a new request then). An instant command is stopped by stop
    /// words; other words are not for it. The task loop takes stop,
    /// continue and follow-ups itself. False when nothing ran to take them.
    @discardableResult
    public func say(_ text: String) async -> Bool {
        if instant != nil {
            let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if UserWords.isStop(words) || Instant.match(words, context: InstantContext()) == .stop { await stop() }
            return true
        }
        guard let engine, runningMode != nil else { return false }
        await engine.say(text)
        return true
    }

    /// Stops whatever runs: input stops at once, the model request, a
    /// waiting confirmation and the queue end, held keys are let go.
    public func stop() async {
        wiring.runner.stopInput()
        if let instant {
            instant.cancel()
            await wiring.runner.stop()
        }
        await engine?.stop()
    }

    /// Continue: a paused task goes on; a task stopped by a limit starts
    /// counting again, with a new stream of events (nil when nothing
    /// continued).
    public func resume() async -> AsyncStream<EngineEvent>? {
        guard let engine else { return nil }
        if runningMode != nil {
            await engine.resume()
            return nil
        }
        guard let end = await engine.lastEnd, end.reason.canContinue, let mode = await engine.lastRequest?.mode
        else { return nil }
        await warmUp(lastScope)
        let stream = begin(mode: mode)
        await engine.resume()
        return stream
    }

    /// Guide mode: the user pressed Next on the island.
    public func nextGuideStep() async {
        await engine?.nextGuideStep()
    }

    /// The user took over (takeover mode) or worked in the target app.
    public func userTookOver() async {
        if instant != nil {
            await stop()
            return
        }
        await engine?.userTookOver()
    }

    /// macOS secure input turned on or off.
    public func secureInputChanged(_ on: Bool) async {
        await engine?.secureInputChanged(on)
    }

    // MARK: inside

    private func frontApp() async -> InstantApp? {
        if let app = await wiring.probe?.frontApp() { return InstantApp(app) }
        if let app = await wiring.frames.latest?.frontApp { return InstantApp(app) }
        return nil
    }

    /// A new stream for the task that starts now.
    private func begin(mode: RunMode) -> AsyncStream<EngineEvent> {
        sink?.finish()
        let (stream, sink) = AsyncStream<EngineEvent>.makeStream(bufferingPolicy: .unbounded)
        self.sink = sink
        runningMode = mode
        return stream
    }

    private func deliver(_ event: EngineEvent, coolDown cool: Bool = true) {
        sink?.yield(event)
        onEvent(event, runningMode ?? .background)
        if case .finished = event {
            sink?.finish()
            sink = nil
            runningMode = nil
            if cool { coolDown(after: 0) }
        }
    }

    private func finish(_ outcome: TaskOutcome) {
        deliver(.finished(outcome))
    }

    /// The task loop for these models; kept while the choice stays the same.
    private func engine(for models: PlanningModels) async -> TaskEngine {
        if let engine, engineKey == models.key { return engine }
        enginePump?.cancel()
        // The old loop no longer hears the stop: one hook per engine in use,
        // however often the choice changes.
        await engine?.detachStopSwitch()
        let w = wiring
        let engine = TaskEngine(
            EngineDependencies(
                planner: models.planner, judge: models.judge, runner: w.runner, userGate: w.userGate, frames: w.frames,
                elements: w.elements, probe: w.probe, clock: w.clock, log: w.log, stopSwitch: w.stopSwitch,
                trustsDone: models.trustsDone),
            limits: w.limits)
        await engine.attachStopSwitch()
        self.engine = engine
        engineKey = models.key
        let events = engine.events
        enginePump = Task { [weak self] in
            for await e in events {
                guard let self else { return }
                await self.fromEngine(e, engine)
            }
        }
        return engine
    }

    private func fromEngine(_ event: EngineEvent, _ source: TaskEngine) {
        guard source === engine, instant == nil else { return }
        // Before a task starts the loop may report idle or listening.
        guard runningMode != nil else { return }
        deliver(event)
    }

    // MARK: instant commands

    /// Runs one instant command. One that a newer request replaced (it was
    /// stopped, but may still be winding down) reports nothing more: its end
    /// must not end the newer task's stream.
    private func runInstant(_ intent: InstantIntent, request: AgentRequest, id: UInt64) async {
        defer { if instantID == id { instant = nil } }
        func deliver(_ event: EngineEvent) { if instantID == id { self.deliver(event) } }
        func finish(_ outcome: TaskOutcome) { deliver(.finished(outcome)) }
        let runner = wiring.runner
        let clock = wiring.clock
        // The user started it: Esc twice may stop it again.
        wiring.stopSwitch?.rearm()
        await runner.attachStopSwitch()
        runner.allowInput()
        await runner.beginTask()
        deliver(.state(.starting))
        var frame = await wiring.frames.latest
        if frame == nil, intent.needsFrame {
            let version = await wiring.frames.version
            _ = await wiring.frames.waitForUpdate(after: version, timeout: Self.instantFrameWait)
            frame = await wiring.frames.latest
        }
        if Task.isCancelled { return finish(TaskOutcome(state: .stopped, summary: nil, failure: .cancelled)) }
        let lines: [ParsedLine]
        do {
            lines = try Instant.commands(
                intent, width: frame?.width ?? 1280, height: frame?.height ?? 800,
                pointer: frame.flatMap { pointer($0) })
            if intent.needsFrame, frame == nil { throw InstantError.noFrame }
        } catch {
            await wiring.log?.event("instant_refused", ["code": error.code])
            return finish(TaskOutcome(state: .failed, summary: nil, failure: .notFound))
        }
        var table: ElementTable?
        if let frame {
            table = await wiring.elements?.waitFor(seq: frame.seq, width: frame.width, height: frame.height, timeout: 0)
        }
        var target: TargetProcess?
        if let app = frame?.frontApp {
            target = await wiring.probe?.process(for: app) ?? TargetProcess(pid: app.pid, startedAt: .distantPast, bundleID: app.bundleID)
        }
        deliver(.target(target))
        deliver(.state(.working))
        for (i, line) in lines.enumerated() {
            let text = StepText.of(line)
            deliver(.step(StepUpdate(id: i + 1, text: text, status: .active)))
            let context = RunContext(
                origin: request.origin, mode: request.mode, target: target, app: frame?.frontApp, frame: frame,
                table: table, taskText: request.text)
            let report = await runner.run(line, context: context) { [weak self] note in
                await self?.note(note, id: id)
            }
            if report.performed {
                memory.recordExecuted(line.command, at: clock.now())
                let ms = Int(((report.result.postedAt ?? report.finishedAt) - report.startedAt) * 1000)
                deliver(.step(StepUpdate(id: i + 1, text: text, status: .done, durationMs: max(0, ms))))
                continue
            }
            deliver(.step(StepUpdate(id: i + 1, text: text, status: .failed)))
            let code = report.result.code ?? .eventFailed
            if Task.isCancelled || code == .cancelled {
                return finish(TaskOutcome(state: .stopped, summary: nil, failure: .cancelled))
            }
            return finish(TaskOutcome(state: .failed, summary: nil, failure: code))
        }
        finish(TaskOutcome(state: .done, summary: nil, failure: nil))
    }

    private func note(_ note: RunnerNote, id: UInt64) {
        guard instantID == id else { return }
        switch note {
        case .confirming(let request):
            deliver(.state(.confirming))
            deliver(.confirm(request))
        case .answered:
            deliver(.state(.working))
        }
    }
}

extension InstantIntent {
    /// Scrolls, clicks, keys and typing act on the shared screen and need a
    /// frame; `open` and `stop` do not.
    var needsFrame: Bool {
        switch self {
        case .open, .stop: false
        default: true
        }
    }
}

extension Error {
    /// A short code for logs (no values).
    fileprivate var code: String {
        if let e = self as? InstantError { return e.code }
        return String(describing: type(of: self))
    }
}
