// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// The one exit for every action.
///
/// Model lines from the task loop, instant commands, external tools through
/// the MCP server, Antigravity and the realtime model all hand their lines
/// to `run`. For each line, in order:
///
/// 1. a line runs once: the same parsed line handed over again (a resent
///    tool call, a reconnect) is refused;
/// 2. the safety gate decides (the assessment made while the model was still
///    writing, checked again in command order with the focus and the element
///    under the point read now);
/// 3. a line that asks waits for the user's answer in the island; no answer
///    in time means it does not run. After Allow the focus, the element
///    under the point and secure input are read again: a different target,
///    or a check that now refuses or asks about something else, fails the
///    line as `staleTarget` so the task plans again;
/// 4. explain mode and dry runs stop here: the input backend is never called;
/// 5. checks just before acting: a frame that went stale near the point, an
///    element that changed since it was listed, keys about to go to an app
///    that is not in front (brought back once, then refused), secure input
///    (only a line the user just allowed runs, and releases);
/// 6. only now is an `ExecutionPermit` issued, for this line, target and mode,
///    and the backend acts.
///
/// Lines run one at a time, in the order they arrive. `stop()` stops the
/// backend's input at once (without waiting for the line in flight), drops
/// what is waiting, makes lines in flight end without acting, and lets go of
/// every key and button the backend holds.
public actor CommandRunner {
    private let gate: SafetyGate
    private let input: any InputBackend
    private let userGate: any UserGate
    private let clock: any SessionClock
    private let frames: FrameStore?
    private let probe: (any TargetProbe)?
    private let stopSwitch: StopSwitch?
    /// Pixels around a command's point that count for the stale-frame check.
    public private(set) var staleRadius: Int

    private var seen = SeenCommands()
    private var generation: UInt64 = 0
    private var busy = false
    private var lane: [(id: UInt64, continuation: CheckedContinuation<Bool, Never>)] = []
    private var nextTicket: UInt64 = 0
    /// Lines handed to the backend, for tests and logs.
    public private(set) var sentCount = 0

    public init(
        gate: SafetyGate, input: any InputBackend, userGate: any UserGate, clock: any SessionClock,
        frames: FrameStore? = nil, probe: (any TargetProbe)? = nil, stopSwitch: StopSwitch? = nil,
        limits: EngineLimits = EngineLimits()
    ) {
        self.gate = gate
        self.input = input
        self.userGate = userGate
        self.clock = clock
        self.frames = frames
        self.probe = probe
        self.stopSwitch = stopSwitch
        staleRadius = limits.staleRadius
    }

    /// Takes the stale-check radius of `limits` (the task loop passes its
    /// own when a task starts).
    public func apply(_ limits: EngineLimits) {
        staleRadius = limits.staleRadius
    }

    private var stopToken: StopSwitch.Token?
    private var tripToken: StopSwitch.Token?

    // MARK: control

    /// Lets the process-wide stop (Esc twice, the Stop button, quitting)
    /// stop the backend's input on the tripping thread, before the trip
    /// returns, then let go of every key and button before anything else of
    /// the stop runs.
    public func attachStopSwitch() {
        guard stopToken == nil, let s = stopSwitch else { return }
        let input = self.input
        tripToken = s.onTrip { input.stop() }
        stopToken = s.register(.releaseInput) { [weak self] in await self?.stop() }
    }

    /// Stops the backend's input at once, from any thread, without waiting
    /// for this actor or the line in flight: no further event goes out until
    /// `allowInput()`. `stop()` does this first.
    public nonisolated func stopInput() { input.stop() }

    /// Allows input again after a stop: the task loop calls it when a task
    /// starts or continues after a pause.
    public nonisolated func allowInput() { input.resetStop() }

    /// A new task: the gate forgets the sites it opened and the typed line.
    public func beginTask() async {
        await gate.beginTask()
    }

    /// Input stops at once, lines in flight end without acting, waiting
    /// lines are dropped, and every key and button is let go. Input stays
    /// stopped until `allowInput()`.
    public func stop() async {
        // First, without queueing: `releaseAll` below waits for the line in
        // flight, and the stopped backend ends it at its next event.
        input.stop()
        generation &+= 1
        let waiting = lane
        lane = []
        for w in waiting { w.continuation.resume(returning: false) }
        await releaseAll()
    }

    /// Lets go of every key and mouse button the backend holds.
    public func releaseAll() async {
        await input.releaseAll()
        await gate.releasedAll()
    }

    /// Keys and buttons held by lines that ran, as the rules name them.
    public func heldKeys() async -> Set<String> {
        await gate.held
    }

    // MARK: assess

    /// The gate's verdict for a line, with the focus, the element under the
    /// point and the web areas read now. Safe to call while other lines run:
    /// it changes nothing.
    public func assess(_ line: ParsedLine, context: RunContext) async -> GateVerdict {
        let policy = await policyContext(line.command, context)
        return await gate.assess(line, context: policy)
    }

    // MARK: run

    /// Runs one line. `verdict` is the assessment made earlier for this very
    /// line (by `assess`); any other verdict is ignored and the line is
    /// assessed again. `notify` hears about confirmations.
    public func run(
        _ line: ParsedLine, context: RunContext, verdict: GateVerdict? = nil,
        notify: (@Sendable (RunnerNote) async -> Void)? = nil
    ) async -> RunReport {
        let started = clock.now()
        let gen = generation
        var trace = Trace(line: line, startedAt: started)
        guard seen.take(line.id.uuidString) else {
            return trace.end(.failure(.permitRejected, detail: "this line already ran"), clock.now())
        }
        guard await enterLane() else { return trace.end(.failure(.cancelled, detail: "stopped"), clock.now()) }
        defer { exitLane() }
        if halted(gen) { return trace.end(.failure(.cancelled, detail: "stopped"), clock.now()) }

        var allowFast = true
        var confirmed = false
        var current = verdict?.lineID == line.id ? verdict : nil
        for _ in 0..<2 {
            var policy = await policyContext(line.command, context)
            let assessed: GateVerdict
            if let current, allowFast {
                assessed = current
            } else {
                assessed = await gate.assess(line, context: policy, allowFast: allowFast)
            }
            var final = await gate.finalize(assessed, line: line, context: policy)
            if context.confirmEveryAction, case .allow = final.decision, Self.asksForOrigin(line.command) {
                // Not the user's own request: the user allows each action.
                final = final.asking(.externalRequest)
            }
            trace.decided(final, at: clock.now())
            if halted(gen) { return trace.end(.failure(.cancelled, detail: "stopped"), clock.now()) }

            switch final.decision {
            case .deny(let reason):
                return trace.end(.failure(.denied, detail: "refused: \(reason)"), clock.now())
            case .ask:
                if !context.mode.performsInput {
                    trace.wouldAsk = true
                    break
                }
                let timeout = await gate.settings.confirmTimeout
                guard
                    let request = ConfirmBuilder.request(
                        for: final, appName: context.app?.name, now: clock.now(), timeout: timeout)
                else { return trace.end(.failure(.denied, detail: "no confirmation"), clock.now()) }
                await notify?(.confirming(request))
                let asked = clock.now()
                let users = self.userGate
                let outcome = await TimedCall.run(timeout: timeout, clock: clock) { await users.confirm(request) }
                trace.userWait += clock.now() - asked
                let answer: ConfirmAnswer
                switch outcome {
                case .value(let a): answer = a
                case .timedOut: answer = .timeout
                case .cancelled: return trace.end(.failure(.cancelled, detail: "stopped"), clock.now())
                }
                trace.answer = answer
                await notify?(.answered(answer))
                if halted(gen) { return trace.end(.failure(.cancelled, detail: "stopped"), clock.now()) }
                switch answer {
                case .allow: break
                case .refuse: return trace.end(.failure(.refused, detail: "the user declined"), clock.now())
                case .timeout: return trace.end(.failure(.confirmTimeout, detail: "no answer in time"), clock.now())
                }
                // The answer may come up to the confirmation timeout later:
                // read the focus, the element under the point and secure
                // input again. The user allowed this line on that target;
                // anything else is planned again.
                let now = await policyContext(line.command, context)
                if let moved = Self.targetMoved(line.command, before: policy, after: now) {
                    return trace.end(.failure(.staleTarget, detail: moved), clock.now())
                }
                let again = await gate.finalize(assessed, line: line, context: now)
                if halted(gen) { return trace.end(.failure(.cancelled, detail: "stopped"), clock.now()) }
                if !Self.stillAllowed(again, asked: final) {
                    return trace.end(
                        .failure(.staleTarget, detail: "the check changed while the confirmation waited"), clock.now())
                }
                policy = now
                confirmed = true
            case .allow:
                break
            }

            let result = await act(
                line, context: context, verdict: final, policy: policy, confirmed: confirmed, gen: gen, trace: &trace)
            if !result.ok, result.code == .accessibilityFailed, final.axOnly, allowFast {
                // The fast lane promised accessibility only: never fall back
                // to a click; check the line again without the fast lane.
                allowFast = false
                current = nil
                continue
            }
            return trace.end(result, clock.now())
        }
        return trace.end(.failure(.accessibilityFailed, detail: "accessibility could not do it"), clock.now())
    }

    /// Steps 4 to 6: no input in explain mode and dry runs; the checks just
    /// before acting; the permit; the backend.
    private func act(
        _ line: ParsedLine, context: RunContext, verdict: GateVerdict, policy: PolicyContext, confirmed: Bool,
        gen: UInt64, trace: inout Trace
    ) async -> ActionResult {
        let command = line.command
        if command.isShow || command.isMeta { return ActionResult(ok: true, via: .none, postedAt: clock.now()) }
        if case .wait(let ms) = command {
            guard context.mode.performsInput else { return ActionResult(ok: true, via: .none) }
            do {
                try await clock.sleep(seconds: Double(ms) / 1000)
            } catch {
                return .failure(.cancelled, detail: "stopped")
            }
            return ActionResult(ok: true, via: .none, postedAt: clock.now())
        }
        // Explain mode and dry runs never reach the backend (checked again
        // when the permit is redeemed).
        guard context.mode.performsInput else { return ActionResult(ok: true, via: .none) }
        guard command.usesInput else { return .failure(.unsupported, detail: "not an action") }

        if let point = command.actionPoint, let frames, let frame = context.frame,
            await frames.isStale(seq: frame.seq, point: point, radius: staleRadius)
        {
            return .failure(.staleTarget, detail: "the screen changed near this point since it was planned")
        }
        if let ref = command.element, let table = context.table, table.id == ref.table,
            let listed = table.items[ref.number], let probe
        {
            switch await probe.reread(listed, in: table) {
            case .gone:
                return .failure(.notFound, detail: "element #\(ref.number) is gone")
            case .found(let now) where Self.changed(listed, now):
                return .failure(.staleTarget, detail: "element #\(ref.number) changed since it was listed")
            case .changed(let why):
                return .failure(.staleTarget, detail: "element #\(ref.number) changed since it was listed (\(why))")
            default:
                break
            }
        }
        if context.mode == .takeover, command.sendsKeys, let expected = context.keysGoTo {
            if let problem = await keysTargetProblem(expected) { return problem }
        }
        // Secure input (a password field has focus): only the line the user
        // just allowed may run; letting go of keys and buttons always may.
        if !confirmed, !command.letsGo, let probe, await probe.secureInput() {
            return .failure(.secureInput, detail: "secure input is on; only a step the user allowed runs")
        }
        if halted(gen) { return .failure(.cancelled, detail: "stopped") }

        let target: TargetProcess
        if let t = context.target {
            target = t
        } else if case .open = command {
            target = .launchServices
        } else {
            return .failure(.targetGone, detail: "no target app")
        }
        guard let permit = ExecutionPermit(line: line, target: target, mode: context.mode, origin: context.origin) else {
            return .failure(.modeForbidsInput, detail: "this mode performs no input")
        }
        trace.sent = true
        sentCount += 1
        let result = await input.perform(
            line, permit: permit, target: target, frame: context.frame, table: context.table, mode: context.mode,
            axOnly: verdict.axOnly)
        await gate.noteRan(line, context: policy)
        return result
    }

    /// In takeover mode keys go to the app in front. When it is not the app
    /// they are meant for (a confirmation elsewhere took the focus, `open`
    /// did not bring the app forward), bring it back once and look again.
    private func keysTargetProblem(_ expected: AppExpectation) async -> ActionResult? {
        guard let probe, let front = await probe.frontApp() else { return nil }
        if expected.matches(front) { return nil }
        if await probe.activate(expected), let again = await probe.frontApp(), expected.matches(again) { return nil }
        return .failure(.targetNotFrontmost, detail: "\(expected.name) is not in front; nothing was typed")
    }

    /// What the line acts on, read again after the user allowed it, is not
    /// what was assessed: for a line without `#N` that goes to the focus,
    /// the focused element; for a click, the element under the point.
    /// Returns why, or nil when it is the same. `#N` elements are read again
    /// just before acting in any case.
    static func targetMoved(_ command: Command, before: PolicyContext, after: PolicyContext) -> String? {
        if command.element == nil, command.readsFocus {
            switch (before.focus, after.focus) {
            case (nil, nil):
                break
            case (let a?, let b?)
            where SafetyGate.sameTarget(a.element, b.element) && a.inWebArea == b.inWebArea
                && a.inToolbar == b.inToolbar:
                break
            default:
                return "the focus moved while the confirmation waited"
            }
        }
        switch (before.pointHit, after.pointHit) {
        case (nil, nil):
            break
        case (let a?, let b?)
        where a.x == b.x && a.y == b.y && SafetyGate.sameTarget(a.element, b.element) && a.inWebArea == b.inWebArea
            && abs(a.rect.x - b.rect.x) <= 2 && abs(a.rect.y - b.rect.y) <= 2
            && abs(a.rect.width - b.rect.width) <= 2 && abs(a.rect.height - b.rect.height) <= 2:
            break
        default:
            return "the element under the point changed while the confirmation waited"
        }
        return nil
    }

    /// The check made again after the user allowed a line still asks the
    /// same question (or now allows it). Anything stricter, or a question
    /// about something else (another reason, kind, target, site or text),
    /// was never put to the user.
    /// Lines that ask when every action of a request must be allowed: all
    /// that act, except letting go of keys and buttons. Waiting, talking
    /// and drawing do not act.
    static func asksForOrigin(_ command: Command) -> Bool {
        command.usesInput && !command.letsGo
    }

    static func stillAllowed(_ again: GateVerdict, asked: GateVerdict) -> Bool {
        switch again.decision {
        case .allow:
            return true
        case .deny:
            return false
        case .ask:
            return again.decision == asked.decision && again.kind == asked.kind && again.permanent == asked.permanent
                && again.secure == asked.secure && again.targetName == asked.targetName && again.host == asked.host
                && again.url == asked.url && again.typed == asked.typed
        }
    }

    /// Role, any name or the position differs (positions within 2 pixels count as equal).
    static func changed(_ a: UIElementInfo, _ b: UIElementInfo) -> Bool {
        if a.role != b.role || a.subrole != b.subrole { return true }
        if a.title != b.title || a.label != b.label || a.placeholder != b.placeholder || a.identifier != b.identifier {
            return true
        }
        let r = a.rect
        let s = b.rect
        return abs(r.x - s.x) > 2 || abs(r.y - s.y) > 2 || abs(r.width - s.width) > 2 || abs(r.height - s.height) > 2
    }

    private func halted(_ gen: UInt64) -> Bool {
        gen != generation || Task.isCancelled || stopSwitch?.isStopped == true
    }

    // MARK: policy context

    private func policyContext(_ command: Command, _ c: RunContext) async -> PolicyContext {
        var focus: FocusInfo?
        var secure = false
        var hit: PointHit?
        var web: [Int: Bool] = [:]
        if let probe {
            switch command {
            case .type, .press, .hold, .typeElement, .pressElement:
                focus = await probe.focus()
            default:
                break
            }
            if command.changesScreen { secure = await probe.secureInput() }
            switch command {
            case .click(let x, let y, _, _), .double(let x, let y), .drag(let x, let y, _, _):
                if let frame = c.frame { hit = await probe.element(atX: x, y: y, frame: frame) }
            default:
                break
            }
            if let table = c.table, command.element != nil { web = await probe.webArea(of: table) }
        }
        return PolicyContext(
            origin: c.origin, mode: c.mode, app: c.app, table: c.table, frame: c.frame, webArea: web, pointHit: hit,
            focus: focus, secureInput: secure, focusSetThisRound: c.focusSetThisRound, plannedHeld: c.plannedHeld,
            taskText: c.taskText, recentActions: c.recentActions, round: c.round, taskTextIsUsers: c.taskTextIsUsers)
    }

    // MARK: lane

    private func enterLane() async -> Bool {
        if !busy {
            busy = true
            return true
        }
        nextTicket &+= 1
        let id = nextTicket
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                    return
                }
                lane.append((id, continuation))
            }
        } onCancel: {
            Task { await self.leaveLane(id) }
        }
    }

    private func leaveLane(_ id: UInt64) {
        guard let i = lane.firstIndex(where: { $0.id == id }) else { return }
        lane.remove(at: i).continuation.resume(returning: false)
    }

    private func exitLane() {
        if lane.isEmpty {
            busy = false
        } else {
            lane.removeFirst().continuation.resume(returning: true)
        }
    }
}

/// Collects what happened to one line on its way through the runner.
private struct Trace {
    let line: ParsedLine
    let startedAt: Double
    var assessedAt: Double?
    var verdict: GateVerdict?
    var answer: ConfirmAnswer?
    var wouldAsk = false
    var sent = false
    var userWait = 0.0

    init(line: ParsedLine, startedAt: Double) {
        self.line = line
        self.startedAt = startedAt
    }

    mutating func decided(_ v: GateVerdict, at t: Double) {
        verdict = v
        if assessedAt == nil { assessedAt = t }
    }

    func end(_ result: ActionResult, _ now: Double) -> RunReport {
        RunReport(
            line: line, result: result, decision: verdict?.decision, step: verdict?.step,
            source: verdict?.assessment.source, kind: verdict?.kind, answer: answer, wouldAsk: wouldAsk, sent: sent,
            startedAt: startedAt, assessedAt: assessedAt, finishedAt: now, userWait: userWait)
    }
}
