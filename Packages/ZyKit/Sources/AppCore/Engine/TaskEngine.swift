// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// Everything the task loop works with.
public struct EngineDependencies: Sendable {
    public var planner: any Planner
    /// The fast judge for completion and plan checks; nil when none is set up.
    public var judge: (any Judge)?
    /// The one exit for actions.
    public var runner: CommandRunner
    public var userGate: any UserGate
    public var frames: FrameStore
    public var elements: ElementFeed?
    public var probe: (any TargetProbe)?
    public var clock: any SessionClock
    public var log: (any EngineLog)?
    public var stopSwitch: StopSwitch?
    /// Single-model mode: with no judge, the task model's `done` is taken
    /// as done once the local checks pass (the last action changed the
    /// screen, the opened app is in front), not as unverified.
    public var trustsDone = false

    public init(
        planner: any Planner, judge: (any Judge)?, runner: CommandRunner, userGate: any UserGate, frames: FrameStore,
        elements: ElementFeed? = nil, probe: (any TargetProbe)? = nil, clock: any SessionClock,
        log: (any EngineLog)? = nil, stopSwitch: StopSwitch? = nil, trustsDone: Bool = false
    ) {
        self.trustsDone = trustsDone
        self.planner = planner
        self.judge = judge
        self.runner = runner
        self.userGate = userGate
        self.frames = frames
        self.elements = elements
        self.probe = probe
        self.clock = clock
        self.log = log
        self.stopSwitch = stopSwitch
    }
}

/// The task loop: plans with the model round by round and carries the lines
/// out through the command runner.
///
/// One round:
/// 1. wait for a usable frame (none while capture is held);
/// 2. take the element table of that frame, waiting at most 200 ms;
/// 3. send the prompt and stream the reply;
/// 4. each complete line is parsed and its safety assessment starts at once
///    (assessments run side by side), then it joins the queue;
/// 5. the queue runs strictly in order: stop check, repeat check, the
///    assessment, a confirmation if needed, the checks just before acting,
///    the action, the result;
/// 6. after the reply and the queue, wait for the screen to react (at most
///    1.5 s) and plan the next round.
///
/// The reply is cut at `done` or after 12 valid lines. At most 6
/// screen-changing lines run per round. A line that changes the screen a lot
/// (`open`, a dialog button, a submit) ends the round's clicks and keys.
/// A failed line drops the rest of the round. The loop stops at 30 rounds,
/// 5 minutes of work (waiting for the user does not count) or 3 rounds
/// without progress; the user may continue after a limit.
///
/// The UI only reads `events`.
public actor TaskEngine {
    public nonisolated let events: AsyncStream<EngineEvent>
    let sink: AsyncStream<EngineEvent>.Continuation
    let deps: EngineDependencies
    public let limits: EngineLimits

    /// The one exit for actions; other origins (MCP, Antigravity, realtime)
    /// share it.
    public nonisolated var runner: CommandRunner { deps.runner }

    var machine = TaskStateMachine()
    public var state: TaskState { machine.state }
    /// How the last task ended.
    public internal(set) var lastEnd: EngineEnd?
    /// The steps the last dry run listed.
    public internal(set) var plannedSteps: [PlannedStep] = []
    /// Every command timing of the current or last task.
    public internal(set) var timings: [CommandTiming] = []
    /// The last task asked for. After a dry run, "Run it" starts this request
    /// again in a mode that acts: it plans anew and never replays old points.
    public internal(set) var lastRequest: TaskRequest?

    var job: LoopJob?
    var nextJobID: UInt64 = 0
    var round: RoundState?
    var loopTask: Task<Void, Never>?
    var roundTask: Task<RoundEnd, Never>?
    var readerTask: Task<ReaderEnd, Never>?
    var watcherTask: Task<Void, Never>?
    var earlyDoneTask: Task<Void, Never>?
    var interrupt: LoopInterrupt?
    var waiter: CheckedContinuation<LoopSignal, Never>?
    var endWaiters: [CheckedContinuation<TaskOutcome, Never>] = []
    var stopToken: StopSwitch.Token?
    /// Secure input as `SecureInputWatch` last reported it.
    var secureInputSeen = false

    public init(_ deps: EngineDependencies, limits: EngineLimits = EngineLimits()) {
        self.deps = deps
        self.limits = limits
        (events, sink) = AsyncStream<EngineEvent>.makeStream(bufferingPolicy: .unbounded)
    }

    /// Hooks the process-wide stop (Esc twice, the Stop button, quitting)
    /// to this engine: the task stops and the queue is cleared.
    public func attachStopSwitch() async {
        guard stopToken == nil, let s = deps.stopSwitch else { return }
        await deps.runner.attachStopSwitch()
        stopToken = s.register(.clearQueue) { [weak self] in await self?.stop() }
    }

    /// Unhooks this engine from the process-wide stop, when another engine
    /// takes its place (the model choice changed). The shared command
    /// runner stays attached.
    public func detachStopSwitch() {
        guard let token = stopToken else { return }
        deps.stopSwitch?.remove(token)
        stopToken = nil
    }

    // MARK: public control

    /// The user started talking (the island shows it listening).
    public func listening() {
        if job == nil || job?.ended == true { move(.listening) }
    }

    /// Words heard so far; `final` when the user finished speaking.
    public func heard(_ text: String, final: Bool) {
        sink.yield(.heard(text, final: final))
    }

    /// Starts a task. False when one is already under way.
    @discardableResult
    public func start(_ request: TaskRequest) async -> Bool {
        if let job, !job.ended { return false }
        if !request.origin.isExternal { deps.stopSwitch?.rearm() }
        if request.mode.performsInput { allowInput() }
        nextJobID += 1
        let id = nextJobID
        job = LoopJob(id: id, request: request, startedAt: deps.clock.now())
        lastRequest = request
        plannedSteps = []
        timings = []
        lastEnd = nil
        interrupt = nil
        move(.starting)
        await deps.frames.apply(limits)
        await deps.runner.apply(limits)
        await deps.runner.beginTask()
        loopTask = Task { await self.loop(id) }
        return true
    }

    /// Something the user said while a task runs: stop words stop it,
    /// "continue" continues a paused task, anything else is added to the task
    /// and the current round starts over with it.
    public func say(_ text: String) async {
        guard let job, !job.ended else { return }
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        if UserWords.isStop(words) {
            await stop()
            return
        }
        switch machine.state {
        case .paused:
            if UserWords.isContinue(words) {
                signal(.resume)
            } else {
                self.job?.followUps.append(words)
            }
        case .asking:
            signal(.text(words))
        default:
            self.job?.followUps.append(words)
            interruptRound(.followUp)
        }
    }

    /// The user pressed Continue: a paused task goes on; a task stopped by a
    /// limit starts counting again.
    public func resume() async {
        if machine.state == .paused {
            signal(.resume)
            return
        }
        guard machine.state == .failed, let end = lastEnd, end.reason.canContinue, var j = job else { return }
        // The user chose to go on, as when starting a task: a stop since
        // the limit (Esc twice to end the reading, say) does not end it.
        if !j.request.origin.isExternal { deps.stopSwitch?.rearm() }
        if j.request.mode.performsInput { allowInput() }
        j.ended = false
        j.rounds = 0
        j.noProgress = 0
        j.activeBase = deps.clock.now()
        j.userWait = 0
        j.repeats.reset()
        job = j
        lastEnd = nil
        move(.starting)
        let id = j.id
        loopTask = Task { await self.loop(id) }
    }

    /// The user moved the mouse or typed in takeover mode (or clicked into
    /// the target app in background mode): input stops at once, held keys
    /// are let go and the task pauses. Ignored while the user is expected to
    /// answer (confirming, asking, paused).
    public func userTookOver() async {
        guard let job, !job.ended, machine.state.userInputMeansTakeover else { return }
        // Guide mode never acts: the user's own clicks and keys are the steps.
        if job.request.mode == .guide { return }
        if job.request.mode.performsInput { deps.runner.stopInput() }
        interruptRound(.takeover)
        if job.request.mode.performsInput { await deps.runner.stop() }
    }

    /// macOS secure input turned on or off (from `SecureInputWatch`, through
    /// `followSecureInput`). While it is on, keys are hidden from the event
    /// tap, so Esc twice may not arrive: only the step the user already
    /// allowed may run, then the task pauses until Continue or Stop.
    /// A line in flight that the user did not allow and that sends keys is
    /// stopped at once (its keys could land in the password field).
    public func secureInputChanged(_ on: Bool) async {
        secureInputSeen = on
        guard on, let job, !job.ended, job.request.mode.performsInput else { return }
        guard let r = round, !r.settled, r.abort == nil else { return }
        guard [.starting, .working, .confirming].contains(machine.state) else { return }
        if r.inFlight, r.inFlightSendsKeys, !r.inFlightAllowed, machine.state != .confirming {
            deps.runner.stopInput()
        }
        abortRound(.pause(.secureInput))
    }

    /// Follows secure input changes, in order, until the stream ends. The
    /// app feeds it from `SecureInputWatch`.
    public func followSecureInput(_ changes: AsyncStream<Bool>) async {
        for await on in changes { await secureInputChanged(on) }
    }

    /// Secure input is on, as the watch last reported it or as the probe
    /// reads it now.
    func secureInputOn() async -> Bool {
        if secureInputSeen { return true }
        return await deps.probe?.secureInput() ?? false
    }

    /// Stops the task: input stops at once, the model request, a waiting
    /// confirmation and the queue end, held keys are let go, and nothing
    /// more is sent.
    public func stop() async {
        guard let job, !job.ended else { return }
        // First, without waiting for the line in flight.
        if job.request.mode.performsInput { deps.runner.stopInput() }
        loopTask?.cancel()
        cancelRound()
        signal(.stop)
        if job.request.mode.performsInput { await deps.runner.stop() }
        await end(.stopped, .stopped, failure: .cancelled, released: true)
    }

    /// Waits until the current task ends.
    public func outcome() async -> TaskOutcome? {
        guard let job else { return lastEnd?.outcome }
        if job.ended { return lastEnd?.outcome }
        return await withCheckedContinuation { endWaiters.append($0) }
    }

    // MARK: loop

    func loop(_ id: UInt64) async {
        while !Task.isCancelled, let j = job, j.id == id, !j.ended {
            if deps.stopSwitch?.isStopped == true {
                // Esc twice or the Stop button: no new round goes to the
                // model, even when the loop gets here before the stop
                // sequence reaches this engine.
                await stop()
                return
            }
            if let reason = limitReached(j) {
                await end(.failed, reason, failure: nil)
                return
            }
            guard let frame = await usableFrame(id) else { return }
            if deps.stopSwitch?.isStopped == true {
                await stop()
                return
            }
            if case .takeover? = interrupt {
                // Taken over between rounds: pause, then look again.
                interrupt = nil
                guard await pause(id, reason: .userTookOver) else { return }
                continue
            }
            if j.request.mode.performsInput, await secureInputOn() {
                // Secure input: nothing is planned or run until the user continues.
                interrupt = nil
                guard await pause(id, reason: .secureInput) else { return }
                continue
            }
            interrupt = nil
            let task = Task { await self.playRound(id, frame: frame) }
            roundTask = task
            let result = await task.value
            roundTask = nil
            guard !Task.isCancelled, job?.id == id, job?.ended == false else { return }
            switch result {
            case .next:
                continue
            case .finish(let state, let reason, let failure, let summary):
                await end(state, reason, failure: failure, summary: summary)
                return
            case .modelFailed:
                await end(.failed, .modelFailed, failure: nil)
                return
            case .pause(let reason):
                guard await pause(id, reason: reason) else { return }
            case .interrupted:
                let why = interrupt
                interrupt = nil
                switch why {
                case .takeover?:
                    guard await pause(id, reason: .userTookOver) else { return }
                case .followUp?, nil:
                    self.job?.feedback.append(LoopText.followUp)
                }
            }
        }
    }

    func limitReached(_ j: LoopJob) -> EndReason? {
        if j.rounds >= limits.maxRounds { return .roundLimit }
        if deps.clock.now() - j.activeBase - j.userWait > limits.maxActiveSeconds { return .timeLimit }
        if j.noProgress >= limits.noProgressRounds { return .noProgress }
        return nil
    }

    /// A frame to plan on. Nothing is planned while capture is held; held
    /// for longer than `heldPauseAfter` pauses the task. After a pause the
    /// frame must be newer than the pause.
    func usableFrame(_ id: UInt64) async -> Frame? {
        let frames = deps.frames
        let clock = deps.clock
        var version = -1
        var toldHeld = false
        var heldFrom: Double?
        let firstWaitEnd = clock.now() + limits.firstFrameTimeout
        while !Task.isCancelled, job?.id == id {
            version = await frames.version
            let hold = await frames.hold
            let latest = await frames.latest
            if let hold {
                if !toldHeld {
                    emit(.notice(.captureHeld(hold.reason)))
                    toldHeld = true
                }
                let since = max(hold.since, heldFrom ?? hold.since)
                let left = since + limits.heldPauseAfter - clock.now()
                if left <= 0 {
                    guard await pause(id, reason: .captureHeld) else { return nil }
                    heldFrom = clock.now()
                    continue
                }
                await frames.waitForUpdate(after: version, timeout: left)
                continue
            }
            if toldHeld {
                emit(.notice(.captureResumed))
                toldHeld = false
            }
            if let latest {
                if let after = job?.freshAfter, latest.capturedAt < after {
                    // A new screenshot after a pause; heartbeats bring one soon.
                    let left = after + limits.freshFrameWait - clock.now()
                    if left > 0 {
                        await frames.waitForUpdate(after: version, timeout: left)
                        continue
                    }
                }
                job?.freshAfter = nil
                return latest
            }
            let left = firstWaitEnd - clock.now()
            if left <= 0 {
                await end(.failed, .noFrames, failure: .permissionMissing)
                return nil
            }
            await frames.waitForUpdate(after: version, timeout: left)
        }
        return nil
    }

    /// Lets input go out again (a takeover or a stop left it stopped), unless
    /// the process-wide stop is still tripped.
    func allowInput() {
        if deps.stopSwitch?.isStopped == true { return }
        deps.runner.allowInput()
    }

    /// Pauses until the user continues. False when the task stopped instead.
    func pause(_ id: UInt64, reason: PauseReason) async -> Bool {
        guard job?.id == id, job?.ended == false else { return false }
        if job?.request.mode.performsInput == true { await deps.runner.releaseAll() }
        move(.paused)
        emit(.paused(reason))
        let t0 = deps.clock.now()
        let got = await waitForUser()
        job?.userWait += deps.clock.now() - t0
        guard case .resume = got, job?.id == id, job?.ended == false else { return false }
        if job?.request.mode.performsInput == true { allowInput() }
        job?.hints.append(LoopText.afterPause(reason))
        job?.freshAfter = deps.clock.now()
        move(.working)
        return true
    }

    func waitForUser() async -> LoopSignal {
        if Task.isCancelled { return .stop }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<LoopSignal, Never>) in
                if Task.isCancelled {
                    c.resume(returning: .stop)
                    return
                }
                waiter?.resume(returning: .stop)
                waiter = c
            }
        } onCancel: {
            Task { await self.signal(.stop) }
        }
    }

    func signal(_ s: LoopSignal) {
        let w = waiter
        waiter = nil
        w?.resume(returning: s)
    }

    func interruptRound(_ why: LoopInterrupt) {
        interrupt = why
        cancelRound()
    }

    func cancelRound() {
        readerTask?.cancel()
        watcherTask?.cancel()
        earlyDoneTask?.cancel()
        roundTask?.cancel()
        if let r = round {
            for t in r.assessments { t.cancel() }
        }
    }

    func move(_ next: TaskState) {
        guard machine.move(to: next) else { return }
        sink.yield(.state(next))
    }

    /// An event of the running task; nothing after the task ended, so the
    /// finish is always the last event of a task.
    func emit(_ event: EngineEvent) {
        guard let job, !job.ended else { return }
        sink.yield(event)
    }

    func end(
        _ state: TaskState, _ reason: EndReason, failure: FailureCode?, summary: String? = nil, released: Bool = false
    ) async {
        guard var j = job, !j.ended else { return }
        j.ended = true
        job = j
        cancelRound()
        loopTask?.cancel()
        signal(.stop)
        // However the task ends, no key or button stays down.
        if j.request.mode.performsInput, !released { await deps.runner.releaseAll() }
        move(state)
        let outcome = TaskOutcome(
            state: state, summary: summary, failure: failure, reason: reason, actionsDone: j.actions)
        lastEnd = EngineEnd(
            outcome: outcome, reason: reason, rounds: j.rounds, stepsDone: j.steps.filter(\.done).count,
            actions: j.actions)
        sink.yield(.finished(outcome))
        let waiting = endWaiters
        endWaiters = []
        for w in waiting { w.resume(returning: outcome) }
        if let log = deps.log {
            Task { await log.event("task_end", ["reason": reason.rawValue, "rounds": String(j.rounds)]) }
        }
    }
}
