import AgentHost
import AppCore
import AppKit
import ApplicationServices
import MacBridge
import Providers
import Synchronization

/// Wires the island to the agent: requests go to `AgentSession` (instant
/// commands, the task loop), every action through the one command runner,
/// its safety gate and the Mac input backend. Capture runs only while a
/// request may come or a task runs. Esc twice, the Stop button, the stop
/// shortcut and quitting all stop through the same switch.
@MainActor
final class AgentLauncher: TaskLauncher, TaskGuards {
    private weak var model: AppModel?
    private let effects: SettingsEffectRouter
    private let l10n: L10n
    let session: AgentSession
    /// The session's engine parts (capture, frames, the one command runner).
    let wiring: AgentWiring
    private let taskModels: TaskModels?
    private let clock: SystemSessionClock
    private let stopSignal: InputStopSignal
    private let input: TakeoverInputBackend
    private let mask: PasswordMask
    private let relay: StopRelay
    private let tap: UserInputTap
    private let crashRelease: CrashRelease
    private let names: CatalogResolver
    private let readAloud: ReadAloud?
    private let settingsStore: SettingsStore
    /// Custom instructions, memory and app notes go with each request as
    /// context; the user's own requests are remembered (`MemoryPolicy`).
    private let personal: PersonalData
    private var secureWatch: Task<Void, Never>?
    private var tapRunning = false
    /// The last task's mode (a continued task keeps it).
    private var taskMode: RunMode = .background
    /// Keeps the input watch, the hold watchdog and the secure-input watch
    /// in step with every task, started or continued.
    private lazy var supervisor = TaskSupervisor(guards: self)
    /// The next request came from speech recognition ("open X" then
    /// forgives a misheard app name a little more).
    var nextRequestSpoken = false
    /// The island's frame (Cocoa global coordinates): clicks there are the
    /// user answering, never taking over.
    var islandFrame: () -> CGRect? = { nil }
    /// Called when the chosen model cannot be used (no model, consent, sign-in).
    var onSetupProblem: (ModelSetupProblem) -> Void = { _ in }
    /// Other AI tools and Antigravity; set once the app built them.
    var tools: AgentTools?
    /// The routine a request starts by name ("Save as routine" in History).
    var routine: (String) -> Routine? = { _ in nil }
    /// The runner's input: shows where background actions land.
    private let shownInput: ClickShownInput
    /// Esc on the keyboard while a task runs (the input watch saw it).
    private let escapeHook = EscapeHook()
    var onEscape: @MainActor () -> Void {
        get { escapeHook.action }
        set { escapeHook.action = newValue }
    }

    /// Where background clicks are shown (the drawing overlay).
    func showClicks(on drawing: DrawRelay) {
        shownInput.setShow { [weak drawing] p in
            Task { @MainActor in drawing?.showClick(at: p) }
        }
    }

    init(
        model: AppModel, effects: SettingsEffectRouter, settings: SettingsStore, personal: PersonalData,
        neverLook: NeverLookGuard, l10n: L10n
    ) {
        self.model = model
        settingsStore = settings
        self.personal = personal
        self.effects = effects
        self.l10n = l10n
        let names = CatalogResolver()
        self.names = names
        let clock = SystemSessionClock()
        self.clock = clock
        let stopSignal = InputStopSignal()
        self.stopSignal = stopSignal
        let held = HeldKeysRecord.standard()
        // Keys or buttons left down by a crash or forced quit last time.
        StrayModifiers.release(record: held, poster: CGEventPoster(stop: InputStopSignal()))

        // Capture of the shared screen or app, password fields blacked out,
        // never-look apps left out.
        let mask = PasswordMask.live(neverLook: neverLook)
        self.mask = mask
        let capture = ScreenCapture(clock: clock, masker: mask)
        let reader = AXWorker()
        let feed = ElementFeed(clock: clock)
        let refresher = ElementRefresher(reader: reader, feed: feed)
        let probe = MacTargetProbe(reader: reader)
        let readElements: @Sendable (Frame) async -> Void = { frame in
            guard let app = frame.frontApp, app.pid != getpid(), let target = ProcessLookup.target(pid: app.pid) else {
                return
            }
            mask.setTarget(target)
            await probe.setTarget(target)
            await refresher.frameArrived(
                ElementReadRequest(
                    frameSeq: frame.seq, mapping: frame.mapping, target: target, neverRead: neverLook.list.bundleIDs))
        }
        let screen = AppScreen(capture: capture, onFrame: readElements)
        // Once the screen is quiet after an action, the task loop reads again.
        Task {
            await feed.setReread { frame in
                await readElements(frame)
                await refresher.drain()
            }
        }
        let frames = FrameStore(clock: clock)

        // Input: background and takeover, the hold watchdog, the held-keys record.
        let environment = InputEnvironment(clock: clock, stop: stopSignal, neverLook: neverLook, heldRecord: held)
        let input = Takeover.makeBackend(environment)
        self.input = input
        let backend = input.backend
        crashRelease = CrashRelease(release: CrashRelease.blocking { await backend.releaseAll() })
        crashRelease.install()

        let gate = SafetyGate(settings: effects.engine.safety, judge: nil, clock: clock)
        let stopSwitch = StopSwitch.shared
        // The indicator pointer shows where background actions land.
        let shownInput = ClickShownInput(backend)
        self.shownInput = shownInput
        let runner = CommandRunner(
            gate: gate, input: shownInput, userGate: model.gate, clock: clock, frames: frames, probe: probe,
            stopSwitch: stopSwitch)
        let readAloud = effects.readAloud
        self.readAloud = readAloud
        // Esc twice, the Stop button and the stop shortcut stop reading
        // aloud too, also after the task ended (its summary is read then).
        readAloud?.attach(to: stopSwitch)
        let wiring = AgentWiring(
            clock: clock, screen: screen, frames: frames, elements: feed, probe: probe, gate: gate, runner: runner,
            userGate: model.gate, stopSwitch: stopSwitch)
        self.wiring = wiring
        let session = AgentSession(
            wiring,
            resolver: names,
            pointer: { frame in
                let p = CGEvent(source: nil)?.location ?? .zero
                return Instant.pointer(globalX: p.x, globalY: p.y, mapping: frame.mapping)
            })
        self.session = session

        // Esc twice: input stops on the tap's thread, keys are let go, then
        // the rest of the stop runs.
        relay = StopRelay(
            input: stopSignal, release: { Task { await backend.releaseAll() } },
            rest: { cause in
                stopSwitch.trip(cause == .doubleEscape ? .doubleEscape : .stopButton)
                Task { await session.stop() }
            })
        let relay = self.relay
        tap = UserInputTap(
            clock: clock, input: stopSignal, relay: relay,
            handlers: UserInputTap.Handlers(
                onTakeover: { _ in Task { await session.userTookOver() } },
                onEscape: { [escapeHook] in
                    readAloud?.stop(.escape)
                    escapeHook.fire()
                }))

        // Models from the vendor table, the keychain and the ChatGPT sign-in.
        let consents = ConsentStore(settings: settings)
        let wire = URLSessionWire()
        let chatGPT = ChatGPTSession.shared(consents: consents, wire: wire)
        taskModels = (try? VendorCatalog.bundled()).map { catalog in
            TaskModels(
                catalog: catalog, consents: consents, credentials: KeychainStore(), wire: wire, chatGPT: chatGPT,
                refusedFields: StoredRefusedFields(backend: UserDefaultsSettingsBackend()),
                fastReplies: { [settings] in settings.current.fastReplies })
        }
        Task { await frames.attach(screen) }
        names.load()
        // Esc stops reading aloud also after the task ended: while something
        // is read with no task running, the input watch runs for Esc alone.
        readAloud?.observeBusy { [weak self] _ in
            Task { @MainActor in self?.readingChanged() }
        }
    }

    /// Reading aloud started or ended; the state is read again here, as
    /// changes from different threads may arrive out of order.
    private func readingChanged() {
        supervisor.readingChanged(readAloud?.isBusy ?? false)
    }

    // MARK: TaskLauncher

    func start(_ text: String, mode requested: RunMode, gate: any UserGate, origin asked: RequestOrigin)
        -> AsyncStream<EngineEvent>
    {
        // Another AI tool's words: never a routine by name, never more words
        // for Antigravity, never remembered, and every action asks first.
        let external = asked.isExternal
        let engine = effects.engine
        // Takeover needs the user's permission and a working input watch.
        var mode = requested
        if mode == .takeover, !engine.takeover.allowed || !startTap() { mode = .background }
        let models = planningModels(engine.models)
        let settings = settingsStore.current
        // A saved routine said by name runs its request, as the user's own.
        let routine = external ? nil : self.routine(text)
        let said = routine?.request ?? text
        let origin: RequestOrigin = external ? asked : routine == nil ? .user : .routine
        let request = AgentRequest(
            said, mode: mode, language: SpokenLanguage.detect(said) ?? l10n.language.rawValue,
            spoken: !external && nextRequestSpoken, safety: engine.safety, scope: Self.scope(engine.capture.shareScope),
            models: models, personal: personal.context(settings: settings), origin: origin)
        if routine != nil { model?.markRoutine() }
        let agyChosen = AgyPlan.isChosen(engine.models.task)
        let tools = self.tools
        let personalData = personal
        nextRequestSpoken = false
        let (stream, sink) = AsyncStream<EngineEvent>.makeStream(bufferingPolicy: .unbounded)
        let session = session
        let supervisor = supervisor
        taskMode = mode
        tap.setTolerance(engine.takeover.tolerance)
        if let island = islandFrame() {
            let top = NSScreen.screens.first?.frame.height ?? 0
            tap.setIslandAreas([CGRect(x: island.minX, y: top - island.maxY, width: island.width, height: island.height)])
        }
        let ticket = supervisor.begin(mode: mode)
        Task { @MainActor [weak self] in
            if external, tools?.agyRunning == true {
                // Never more words for the Antigravity task.
                sink.yield(.finished(TaskOutcome(state: .failed, summary: nil, failure: nil)))
                supervisor.abandon(ticket)
                sink.finish()
                return
            }
            if let tools, tools.agyRunning {
                // More words for the running Antigravity task.
                supervisor.abandon(ticket)
                self?.say(said)
                sink.finish()
                return
            }
            switch await session.start(request) {
            case .started(let events, let route):
                // Only requests the model plans are remembered, after the
                // context above was taken; the policy leaves out dry runs,
                // onboarding, routines and memory turned off.
                if case .model = route {
                    personalData.remember(said, origin: request.origin, mode: mode, settings: settings)
                }
                tools?.userTask(true)
                await supervisor.follow(ticket, events) { sink.yield($0) }
                tools?.userTask(false)
            case .toRunningTask:
                supervisor.abandon(ticket)
            case .busy:
                // Another AI tool's task while one runs: nothing started.
                sink.yield(.finished(TaskOutcome(state: .failed, summary: nil, failure: nil)))
                supervisor.abandon(ticket)
            case .setupProblem where external:
                // Antigravity takes only the user's own requests.
                sink.yield(.finished(TaskOutcome(state: .failed, summary: nil, failure: nil)))
                supervisor.abandon(ticket)
            case .setupProblem where agyChosen && tools != nil:
                // Antigravity runs the whole task. Not remembered: memory
                // keeps only requests this app's own model planned.
                guard let tools else { break }
                await supervisor.follow(ticket, tools.startAgy(said, mode: mode)) { sink.yield($0) }
            case .setupProblem(let problem):
                sink.yield(.finished(TaskOutcome(state: .failed, summary: nil, failure: nil)))
                supervisor.abandon(ticket)
                self?.onSetupProblem(problem)
            }
            sink.finish()
        }
        return stream
    }

    func stop() {
        // Input first, on this thread; then the rest of the stop.
        stopSignal.stop()
        if !relay.trigger(.stopButton) {
            let session = session
            Task { await session.stop() }
        }
        supervisor.userStopped()
    }

    /// Esc on the island.
    func escapePressed() {
        supervisor.escapePressed()
        onEscape()
    }

    var userIdleSeconds: Double { tapRunning ? tap.idleSeconds : .infinity }

    /// Continue: a paused task goes on in its own stream; a task a limit
    /// stopped goes on in a new one, with the same guards as a new task.
    func resume() {
        let session = session
        let supervisor = supervisor
        let ticket = supervisor.begin(mode: taskMode)
        Task { @MainActor [weak self] in
            guard let events = await session.resume() else {
                supervisor.abandon(ticket)
                return
            }
            let (stream, sink) = AsyncStream<EngineEvent>.makeStream(bufferingPolicy: .unbounded)
            self?.model?.consume(stream)
            await supervisor.follow(ticket, events) { sink.yield($0) }
            sink.finish()
        }
    }

    /// Guide mode: the user did the step shown (Next).
    func nextStep() {
        let session = session
        Task { await session.nextGuideStep() }
    }

    /// "Check again" after a result that could not be confirmed: the same
    /// request once more, planned anew on a fresh screen.
    func checkAgain() {
        model?.runAgain()
    }

    /// Words for the running task (stop, continue, or more to do); an
    /// instant command hears stop words.
    func say(_ text: String) {
        if tools?.agyRunning == true {
            // Stop words stop agy; anything else is more to do.
            if UserWords.isStop(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                stop()
            } else {
                _ = tools?.say(text)
            }
            return
        }
        let session = session
        Task { await session.say(text) }
    }

    /// The text box opened or the talk key went down: start capturing so an
    /// instant command has a frame at once, and open the connection to the
    /// task model so the first request does not wait for it.
    func prepare() {
        let scope = Self.scope(effects.engine.capture.shareScope)
        let session = session
        let models = try? planningModels(effects.engine.models).get()
        Task {
            // Returns at once; the connection opens while capture starts.
            if let models { await session.prewarm(models) }
            await session.warmUp(scope)
        }
    }

    /// The text box closed without a request.
    func relax() {
        let session = session
        Task { await session.coolDown(after: 10) }
    }

    func shutdown() {
        tools?.shutdown()
        stopSignal.stop()
        tap.stop()
        secureWatch?.cancel()
        input.watchdog.stop()
        crashRelease.uninstall()
        let session = session
        let backend = input.backend
        CrashRelease.blocking {
            await session.stop()
            await backend.releaseAll()
        }()
        mask.endSession()
    }

    // MARK: live conversations

    /// A live conversation starts (the user pressed Start): the stop switch
    /// is armed again (Esc twice stops the conversation), the guards run as
    /// for a task, and capture starts.
    func liveBegan() -> TaskSupervisor.Ticket {
        wiring.stopSwitch?.rearm()
        let runner = wiring.runner
        let session = session
        let scope = Self.scope(effects.engine.capture.shareScope)
        Task {
            await runner.attachStopSwitch()
            await session.warmUp(scope)
        }
        return supervisor.begin(mode: .background)
    }

    /// Before the conversation's first step: the gate takes the safety
    /// settings and the quick check of this moment, as a task does when it
    /// starts (without a judge it would ask the user, or use the last task's
    /// judge). The judge is warmed in the background so its first answer is
    /// in time.
    func prepareLiveGate(judge: (any Judge)?) async {
        await wiring.gate.update(settings: effects.engine.safety)
        await wiring.gate.setJudge(judge)
        if let warm = judge as? PlannerJudge { Task { await warm.warmUp() } }
    }

    /// Keeps capture on while the conversation runs (closing the text box
    /// elsewhere would let it cool down).
    func liveKeepsCapturing() {
        let session = session
        let scope = Self.scope(effects.engine.capture.shareScope)
        Task { await session.warmUp(scope) }
    }

    /// The conversation ended: the guards go, capture cools down.
    func liveEnded(_ ticket: TaskSupervisor.Ticket) {
        supervisor.abandon(ticket)
        relax()
    }

    /// The task model, the judge, and the request a delegated task starts
    /// with, all under the settings of this moment.
    func livePieces(mode: RunMode) -> LivePieces {
        let engine = effects.engine
        let models = planningModels(engine.models)
        let settings = settingsStore.current
        let personalContext = personal.context(settings: settings)
        let language = l10n.language.rawValue
        let safety = engine.safety
        let scope = Self.scope(engine.capture.shareScope)
        let planning = try? models.get()
        return LivePieces(
            grounder: planning.map { PlannerGrounder(planner: $0.planner) },
            checker: planning?.judge.map { JudgeChecker(judge: $0) },
            judge: planning?.judge,
            request: { text in
                AgentRequest(
                    text, mode: mode, language: SpokenLanguage.detect(text) ?? language, safety: safety, scope: scope,
                    models: models, personal: personalContext, origin: .liveModel)
            })
    }

    // MARK: inside

    private func planningModels(_ selection: ModelSelection) -> Result<PlanningModels, ModelSetupProblem> {
        guard let taskModels else { return .failure(.unknownVendor) }
        do {
            return .success(try taskModels.planning(task: selection.task, judge: selection.judge, single: selection.single, clock: clock))
        } catch {
            return .failure(error)
        }
    }

    static func scope(_ setting: ShareScopeSetting) -> ShareScope {
        switch setting {
        case .screen: .display(id: nil)
        case .app(let bundleID): .app(bundleID: bundleID)
        }
    }

    /// Starts the input watch (Esc twice, the user taking over) when the
    /// system allows it. False when it cannot run.
    @discardableResult
    private func startTap() -> Bool {
        if tapRunning { return tap.takeoverAllowed }
        guard ListenAccess.current().canWatchKeys, tap.start() else { return false }
        tap.startTicking()
        tapRunning = true
        return true
    }

    private func stopTap() {
        guard tapRunning else { return }
        tap.stop()
        tapRunning = false
    }

    /// Secure input pauses the task (keys are hidden from the watch then).
    private func startSecureWatch() {
        secureWatch?.cancel()
        let session = session
        let watch = SecureInputWatch(clock: clock) { on in Task { await session.secureInputChanged(on) } }
        secureWatch = Task { await watch.run() }
    }

    // MARK: TaskGuards

    func arm(mode: RunMode) {
        tap.resetStop()
        _ = startTap()
        startSecureWatch()
        // Lets go of a key or button held too long; runs only while a task does.
        input.watchdog.start()
    }

    /// The takeover watch gets the engine's target, never the front app.
    func update(_ watch: TaskWatchState) {
        tap.setTask(TakeoverWatch.TaskContext(state: watch.state, mode: watch.mode, target: watch.target))
    }

    func disarm() {
        input.watchdog.stop()
        tap.setTask(TakeoverWatch.TaskContext())
        stopTap()
        secureWatch?.cancel()
        secureWatch = nil
    }

    /// No task runs: the input watch runs for Esc alone (it has no task,
    /// so it never takes over), when the system lets the app watch keys.
    func listen(_ on: Bool) {
        if on {
            tap.setTask(TakeoverWatch.TaskContext())
            _ = startTap()
        } else {
            stopTap()
        }
    }

    func stopReading() {
        readAloud?.stop(.stopSwitch)
    }
}

/// The capture as the agent sees it: frames go on to the frame store, and
/// the element read of each frame starts before the frame is passed on.
final class AppScreen: ScreenSource {
    let events: AsyncStream<ScreenEvent>
    private let capture: ScreenCapture
    private let task: Task<Void, Never>

    init(capture: ScreenCapture, onFrame: @escaping @Sendable (Frame) async -> Void) {
        self.capture = capture
        let (stream, sink) = AsyncStream<ScreenEvent>.makeStream()
        events = stream
        let source = capture.events
        task = Task {
            for await e in source {
                if case .frame(let f) = e { await onFrame(f) }
                sink.yield(e)
            }
            sink.finish()
        }
    }

    deinit { task.cancel() }

    func start(_ scope: ShareScope) async throws { try await capture.start(scope) }
    func stop() async { await capture.stop() }
}

/// Installed apps and common folders for "open X", read once in the
/// background; until then names pass through unchanged.
final class CatalogResolver: OpenNameResolver {
    private let catalog = Mutex<AppCatalog?>(nil)

    func load() {
        Task.detached(priority: .utility) { [weak self] in
            let apps = InstalledAppScanner.scan(InstalledAppScanner.standardRoots)
            self?.catalog.withLock { $0 = AppCatalog(apps: apps) }
        }
    }

    func resolve(_ name: String, folderOnly: Bool) -> String? {
        catalog.withLock { $0?.resolve(name, folderOnly: folderOnly) }
    }

    func resolve(_ name: String, folderOnly: Bool, tolerance: NameTolerance) -> String? {
        catalog.withLock { $0?.resolve(name, folderOnly: folderOnly, tolerance: tolerance) }
    }
}

/// Esc as the input watch saw it (on its own thread), handed to the main
/// thread for what the app does with it (clearing drawings).
@MainActor
private final class EscapeHook {
    var action: @MainActor () -> Void = {}

    nonisolated func fire() {
        Task { @MainActor in self.action() }
    }
}
