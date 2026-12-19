// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

extension TaskEngine {
    // MARK: one round

    func playRound(_ id: UInt64, frame: Frame) async -> RoundEnd {
        guard var j = job, j.id == id else { return .interrupted }
        j.rounds += 1
        if let opened = j.opened, let front = frame.frontApp, opened.matches(front) { j.opened = nil }
        job = j
        if machine.state == .confirming || machine.state == .asking { move(.working) }
        let table = await deps.elements?.waitFor(
            seq: frame.seq, width: frame.width, height: frame.height, timeout: limits.elementWait)
        var target: TargetProcess?
        if let app = frame.frontApp {
            target =
                await deps.probe?.process(for: app)
                ?? TargetProcess(pid: app.pid, startedAt: Date.distantPast, bundleID: app.bundleID)
        }
        emit(.target(target))
        var attempt = 0
        while true {
            let end = await streamRound(id, frame: frame, table: table, target: target)
            if Task.isCancelled { return .interrupted }
            guard case .modelFailed(let failure, let executed) = end else { return end }
            job?.modelErrorsInRow += 1
            switch failure {
            case .quota:
                emit(.notice(.quotaExhausted(vendor: deps.planner.info.vendor)))
                return .finish(.failed, .quota, nil, nil)
            case .fatal:
                emit(.notice(.modelFailed(vendor: deps.planner.info.vendor, .fatal)))
                return .finish(.failed, .modelFailed, nil, nil)
            case .network:
                if executed {
                    job?.feedback.append(LoopText.modelDropped)
                    if (job?.modelErrorsInRow ?? 0) > limits.modelErrorStops {
                        emit(.notice(.modelFailed(vendor: deps.planner.info.vendor, .network)))
                        return .finish(.failed, .modelFailed, nil, nil)
                    }
                    return .next
                }
                if attempt == 0, (job?.modelErrorsInRow ?? 0) <= limits.modelErrorStops {
                    attempt += 1
                    continue
                }
                emit(.notice(.modelFailed(vendor: deps.planner.info.vendor, .network)))
                return .finish(.failed, .modelFailed, nil, nil)
            }
        }
    }

    /// Sends one request and runs its lines. Returns how the round ended.
    func streamRound(_ id: UInt64, frame: Frame, table: ElementTable?, target: TargetProcess?) async
        -> RoundEnd
    {
        guard let j = job, j.id == id else { return .interrupted }
        let mode = j.request.mode
        let coordinates = deps.planner.info.coordinates
        let held = await deps.runner.heldKeys()
        let context = PlanContext(
            task: j.request.text, followUps: j.followUps, preferences: j.request.preferences(forFront: frame.frontApp),
            steps: j.steps,
            notes: j.notes, screenWidth: frame.width, screenHeight: frame.height, frontApp: frame.frontApp?.name,
            elements: table, heldKeys: held.sorted(), executed: j.executed, feedback: j.feedback, hints: j.hints,
            mode: mode, coordinates: coordinates, turn: j.rounds, maxTurns: limits.maxRounds)
        job?.feedback = []
        job?.hints = []
        let instructions = SystemPrompt.forMode(
            mode,
            PromptOptions(coordinates: coordinates, hasElements: table != nil, userLanguage: j.request.language))
        let request = PlanRequest(
            instructions: instructions, context: ContextBuilder.build(context), frame: frame, table: table,
            userLanguage: j.request.language)
        let requestAt = deps.clock.now()
        round = RoundState(number: j.rounds, frame: frame, table: table, target: target, requestAt: requestAt)
        job?.repeats.beginRound()

        let (items, itemSink) = AsyncStream<RoundItem>.makeStream(bufferingPolicy: .unbounded)
        let reader = Task { await self.read(request, frame: frame, table: table, into: itemSink) }
        readerTask = reader
        if mode.performsInput {
            watcherTask = Task { await self.watchUnexpectedChanges(base: frame, requestAt: requestAt) }
        }
        if mode.performsInput, j.actedWithoutDone, earlyDoneAllowed(j) {
            job?.actedWithoutDone = false
            let number = j.rounds
            earlyDoneTask = Task { await self.earlyDoneCheck(round: number, frame: frame, table: table) }
        }
        for await item in items {
            await process(item)
        }
        round?.settled = true
        let readEnd = await reader.value
        watcherTask?.cancel()
        watcherTask = nil
        readerTask = nil
        if Task.isCancelled { return .interrupted }
        guard var r = round else { return .interrupted }
        logTimings(&r)
        round = r

        if let abort = r.abort {
            switch abort {
            case .finish(let state, let reason, let failure):
                return .finish(state, reason, failure, nil)
            case .pause(let reason):
                return .pause(reason)
            case .failed, .replan, .diverged:
                break
            }
        }
        switch readEnd {
        case .failed(let failure):
            return .modelFailed(failure, executed: r.sent > 0)
        case .finished, .cut:
            job?.modelErrorsInRow = 0
        }
        return await afterRound(r)
    }

    // MARK: reading

    /// Streams the reply, turning complete lines into queue items as they
    /// arrive. Cuts the request at `done` or the line limit.
    func read(
        _ request: PlanRequest, frame: Frame, table: ElementTable?, into items: AsyncStream<RoundItem>.Continuation
    ) async -> ReaderEnd {
        defer {
            items.finish()
            round?.readerDone = true
        }
        let space = deps.planner.info.coordinates
        guard
            var reader = try? ReplyReader(
                width: frame.width, height: frame.height, space: space, table: table,
                maxLines: limits.maxLinesPerReply)
        else { return .failed(.fatal) }
        let watchdog = startWatchdog()
        defer { watchdog.cancel() }
        do {
            if let positioned = deps.planner as? any PositionedPlanner {
                for try await event in positioned.positionedStream(request) {
                    switch event {
                    case .delta(let d):
                        took(reader.delta(d), reader, items)
                    case .usage, .finished:
                        break
                    }
                    if reader.cut || reader.diverged != nil || round?.abort != nil { break }
                }
            } else {
                for try await event in deps.planner.stream(request) {
                    switch event {
                    case .text(let t):
                        took(reader.plain(t), reader, items)
                    case .usage, .finished:
                        break
                    }
                    if reader.cut || round?.abort != nil { break }
                }
            }
        } catch {
            if Task.isCancelled, round?.timedOut == nil { return .cut }
            if error is CancellationError, round?.timedOut == nil { return .cut }
            return .failed(round?.timedOut != nil ? .network : PlannerFailure.of(error))
        }
        if round?.timedOut != nil { return .failed(.network) }
        if Task.isCancelled || round?.abort != nil { return .cut }
        if let why = reader.diverged {
            round?.abort = round?.abort ?? .diverged
            job?.feedback.append(LoopText.replyDiverged)
            if let log = deps.log { Task { await log.event("reply_diverged", ["why": why]) } }
            return .cut
        }
        if reader.cut { return .cut }
        if reader.missing > 0 {
            job?.feedback.append(LoopText.replyGap)
            return .finished
        }
        took(reader.finish(), reader, items)
        if reader.valid == 0 { job?.feedback.append(LoopText.noCommands) }
        return .finished
    }

    /// Queues the lines just read; rejected lines go back to the model.
    func took(_ results: [LineResult], _ reader: ReplyReader, _ items: AsyncStream<RoundItem>.Continuation) {
        let now = deps.clock.now()
        if reader.sawText, round?.firstTokenAt == nil { round?.firstTokenAt = now }
        for result in results {
            switch result {
            case .rejected(let r):
                job?.feedback.append(LoopText.rejected(r.raw, r.reason))
            case .command(let line):
                enqueue(line, at: now, into: items)
            }
        }
    }

    func enqueue(_ line: ParsedLine, at now: Double, into items: AsyncStream<RoundItem>.Continuation) {
        guard var r = round, let j = job else { return }
        var assessment: Task<GateVerdict, Never>?
        // A line that reads the focus, after an earlier line of the round
        // may have moved it, is assessed when it runs instead: an early
        // verdict would judge the old focus (and ask for nothing).
        let early = !(line.command.readsFocus && r.focusMayMove)
        if line.command.movesFocus { r.focusMayMove = true }
        if !line.command.isMeta, early {
            let context = runContext(j, r, line: line)
            let runner = deps.runner
            assessment = Task { await runner.assess(line, context: context) }
            r.assessments.append(assessment!)
        }
        r.plannedHeld = Self.held(after: line.command, r.plannedHeld)
        round = r
        items.yield(RoundItem(line: line, assessment: assessment, lineDoneAt: now))
    }

    static func held(after command: Command, _ held: Set<String>) -> Set<String> {
        var h = held
        switch command {
        case .hold(let key): h.insert(key)
        case .release(let key): h.remove(key)
        case .releaseAll: h.removeAll()
        case .holdMouse: h.insert("mouse")
        case .releaseMouse: h.remove("mouse")
        default: break
        }
        return h
    }

    /// Cuts a request that is too slow: no text within `firstTokenTimeout`,
    /// or no end within `requestTimeout`.
    func startWatchdog() -> Task<Void, Never> {
        let clock = deps.clock
        let first = limits.firstTokenTimeout
        let total = limits.requestTimeout
        let number = round?.number
        return Task {
            do { try await clock.sleep(seconds: first) } catch { return }
            if self.timeOut(round: number, ifNoText: true) { return }
            do { try await clock.sleep(seconds: max(0, total - first)) } catch { return }
            _ = self.timeOut(round: number, ifNoText: false)
        }
    }

    /// True when the request was cut.
    func timeOut(round number: Int?, ifNoText: Bool) -> Bool {
        guard let r = round, r.number == number, !r.readerDone else { return true }
        if ifNoText, r.firstTokenAt != nil { return false }
        round?.timedOut = ifNoText ? .firstToken : .total
        readerTask?.cancel()
        return true
    }

    // MARK: running the queue

    func process(_ item: RoundItem) async {
        guard let j = job, !j.ended, var r = round else { return }
        let line = item.line
        let command = line.command
        if r.abort != nil || Task.isCancelled { return }
        if machine.state == .starting { move(.working) }
        r.verbs.insert(command.verb)
        round = r

        switch command {
        case .done(let summary):
            round?.done = summary
            return
        case .say(let text):
            emit(.say(text))
            return
        case .note(let text):
            job?.notes.append(text)
            round?.progress = true
            return
        case .plan(let steps):
            if let old = job?.steps { job?.guide.replacing(old) }
            job?.steps = steps.map { PlanStep($0) }
            return
        case .task(let op):
            applyTask(op)
            return
        case .inspect:
            job?.feedback.append(LoopText.inspectUnavailable)
            return
        case .ask(let question, let options):
            await askUser(question, options: options)
            return
        default:
            break
        }

        let mode = j.request.mode
        let dry = !mode.performsInput
        if command.usesInput, !dry {
            if job?.repeats.skips(line.canonical) == true {
                job?.feedback.append(LoopText.skippedRepeat(line.canonical))
                return
            }
            if r.bigChange {
                if !r.toldBigChange {
                    job?.feedback.append(LoopText.bigChange)
                    round?.toldBigChange = true
                }
                return
            }
            if command.changesScreen, r.screenChanging >= limits.maxScreenChangingPerRound {
                if !r.toldTooMany {
                    job?.feedback.append(LoopText.tooManyActions(limits.maxScreenChangingPerRound))
                    round?.toldTooMany = true
                }
                return
            }
        }

        if command.usesInput, !dry, !command.letsGo, await secureInputOn() {
            // Secure input: no line runs that the user has not allowed, and
            // none can be allowed now; the task pauses.
            abortRound(.pause(.secureInput))
            return
        }

        let stepID = nextStep()
        let showStep = !command.isShow
        if showStep, !dry { emit(.step(StepUpdate(id: stepID, text: StepText.of(line), status: .active))) }
        let verdict = await item.assessment?.value
        // The round may have been cut while the assessment finished.
        guard job?.id == j.id, !Task.isCancelled, round?.abort == nil else {
            if showStep, !dry { emit(.step(StepUpdate(id: stepID, text: StepText.of(line), status: .skipped))) }
            return
        }
        let seqBefore = await deps.frames.latestSeq
        if command.usesInput {
            round?.inFlight = true
            round?.inFlightSendsKeys = command.sendsKeys
            round?.inFlightAllowed = false
            job?.lastActionAt = deps.clock.now()
        }
        let context = runContext(job ?? j, round ?? r, line: line)
        let id = j.id
        let report = await deps.runner.run(line, context: context, verdict: verdict) { [weak self] note in
            await self?.runnerNote(note, job: id)
        }
        round?.inFlight = false
        round?.inFlightSendsKeys = false
        round?.inFlightAllowed = false
        if command.usesInput { job?.lastActionAt = deps.clock.now() }
        guard job?.id == j.id, job?.ended == false else { return }
        job?.userWait += report.userWait
        record(item, report, seqBefore: seqBefore)

        if dry {
            listPlanned(stepID, line, report)
            return
        }
        await handle(report, item: item, stepID: stepID, showStep: showStep, seqBefore: seqBefore)
        // A step the user allowed ran while secure input was on (or turned
        // it on): nothing more runs, the task pauses.
        if command.usesInput, job?.id == j.id, job?.ended == false, await secureInputOn() {
            abortRound(.pause(.secureInput))
        }
    }

    func handle(_ report: RunReport, item: RoundItem, stepID: Int, showStep: Bool, seqBefore: UInt32) async {
        let line = report.line
        let command = line.command
        let duration = round?.timings.last?.durationMs(endedAt: report.finishedAt)
        if report.result.ok {
            job?.failuresInRow = 0
            if command.isShow {
                emit(.draw(DrawOp.shown(line, frame: round?.frame, table: round?.table, pid: round?.target?.pid)))
                round?.shown += 1
                return
            }
            if showStep { emit(.step(StepUpdate(id: stepID, text: StepText.of(line), status: .done, durationMs: duration))) }
            guard command.usesInput else { return }
            job?.executed.append(ExecutedCommand(StepText.remembered(report), ok: true))
            job?.recent.append(StepText.remembered(report))
            if report.sent { round?.sent += 1 }
            guard report.performed else { return }
            job?.actions += 1
            round?.acted = true
            if command.changesScreen {
                round?.screenChanging += 1
                round?.lastAction = LastAction(line: line, at: report.startedAt, frameSeq: seqBefore)
            }
            if case .open(let name) = command {
                let app = await deps.probe?.appForOpen(name)
                let isLink = (try? OpenTarget.linkURL(name)) != nil
                job?.opened = app.map(AppExpectation.init) ?? (isLink ? nil : AppExpectation(name: name))
            }
            await noteFocus(after: command)
            if await isBigChange(report, seqBefore: seqBefore) { round?.bigChange = true }
            return
        }

        // A line that failed may still have moved the focus part way.
        if command.usesInput, command.mayLeaveFocus { round?.focusSet = nil }
        let code = report.result.code ?? .eventFailed
        if showStep {
            let status: StepUpdate.Status = code == .cancelled ? .skipped : .failed
            emit(.step(StepUpdate(id: stepID, text: StepText.of(line), status: status, durationMs: duration)))
        }
        if code != .cancelled {
            job?.executed.append(ExecutedCommand(StepText.remembered(report), ok: false, detail: code.rawValue))
        }
        if report.sent { round?.sent += 1 }
        switch code {
        case .refused:
            job?.feedback.append(LoopText.userDeclined)
            abortRound(.finish(.stopped, .declined, .refused))
        case .confirmTimeout:
            abortRound(.pause(.confirmUnanswered))
        case .userTookOver:
            abortRound(.pause(.userTookOver))
        case .secureInput:
            // Nothing was sent: the task pauses until the user continues.
            abortRound(.pause(.secureInput))
        case .cancelled:
            abortRound(.failed)
        case .denied:
            if report.step == .mode {
                job?.feedback.append(LoopText.notInGuide(line.canonical))
                return
            }
            if report.decision == .deny(.invalidTarget) {
                // An element number that is not in the table: like a target
                // that cannot be found, the model plans again; it is not a
                // refused action.
                job?.feedback.append(LoopText.failed(line.canonical, .notFound, "no such element in the list"))
                abortRound(.failed)
                return
            }
            if report.step == .hardDeny || report.step == .inOrder {
                job?.hardDenies += 1
            }
            job?.feedback.append(LoopText.refusedByRule(StepText.remembered(report), report.result.detail))
            if (job?.hardDenies ?? 0) >= limits.hardDenyStops {
                abortRound(.finish(.failed, .hardDenied, .denied))
            } else {
                abortRound(.failed)
            }
        case .modeForbidsInput:
            job?.feedback.append(LoopText.notInGuide(line.canonical))
        case .staleTarget, .notFound, .targetNotFrontmost, .targetGone, .occluded, .permitRejected:
            // The screen moved on: tell the model and plan again. These are
            // not failed actions (nothing was sent), so they do not count
            // towards stopping; the round and progress limits still apply.
            job?.feedback.append(LoopText.failed(StepText.remembered(report), code, report.result.detail))
            abortRound(.failed)
        default:
            job?.feedback.append(LoopText.failed(StepText.remembered(report), code, report.result.detail))
            job?.failuresInRow += 1
            if (job?.failuresInRow ?? 0) >= limits.failureStops {
                abortRound(.finish(.failed, .failures, code))
            } else {
                abortRound(.failed)
            }
        }
    }

    /// The rest of the round is dropped: later lines assumed this one worked.
    func abortRound(_ why: RoundAbort) {
        if round?.abort == nil { round?.abort = why }
        readerTask?.cancel()
    }

    func runnerNote(_ note: RunnerNote, job id: UInt64) {
        guard job?.id == id, job?.ended == false else { return }
        switch note {
        case .confirming(let request):
            move(.confirming)
            emit(.confirm(request))
        case .answered(let answer):
            if answer == .allow { round?.inFlightAllowed = true }
            if machine.state == .confirming { move(.working) }
        }
    }

    func askUser(_ question: String, options: [String]) async {
        guard let j = job else { return }
        move(.asking)
        let t0 = deps.clock.now()
        let request = QuestionRequest(question: question, options: options)
        emit(.question(request))
        let users = deps.userGate
        let outcome = await TimedCall.run(timeout: nil, clock: deps.clock) { await users.choose(request) }
        job?.userWait += deps.clock.now() - t0
        guard job?.id == j.id, job?.ended == false else { return }
        switch outcome {
        case .value(let answer?):
            job?.followUps.append(answer)
            job?.feedback.append(LoopText.userAnswered(answer))
            move(.working)
            round?.answered = true
            abortRound(.replan)
        case .value(nil):
            abortRound(.finish(.stopped, .questionDismissed, .cancelled))
        case .timedOut, .cancelled:
            break
        }
    }

    func applyTask(_ op: TaskOp) {
        guard var j = job else { return }
        switch op {
        case .add(let text):
            j.steps.append(PlanStep(text))
        case .activate:
            break
        case .done(let n):
            if n >= 1, n <= j.steps.count, !j.steps[n - 1].done {
                j.steps[n - 1] = PlanStep(j.steps[n - 1].text, done: true)
                round?.progress = true
            }
        }
        job = j
    }

    /// After `focus #N` or `press #N` on a text input: does the focus now sit
    /// there? Then a plain `type` later in the round counts as `type #N`.
    /// Any other line that may move the focus (a click, Tab, `open` ...)
    /// forgets it, whether it ran or failed part way.
    func noteFocus(after command: Command) async {
        let number: Int
        switch command {
        case .focusElement(let e), .pressElement(let e): number = e.number
        default:
            if command.mayLeaveFocus { round?.focusSet = nil }
            return
        }
        round?.focusSet = nil
        guard let el = round?.table?.items[number], let focus = await deps.probe?.focus() else { return }
        let f = focus.element
        if f.role == el.role, (f.title ?? f.label) == (el.title ?? el.label) { round?.focusSet = number }
    }

    func isBigChange(_ report: RunReport, seqBefore: UInt32) async -> Bool {
        let command = report.line.command
        if case .open = command { return true }
        if report.kind == .send { return true }
        if let ref = command.element, let el = round?.table?.items[ref.number],
            el.layer == .dialog || el.layer == .sheet || el.dialog != nil
        {
            return true
        }
        if command.pressesReturn {
            let role = await deps.probe?.focus()?.element.role
            if role != "AXTextArea" { return true }
        }
        guard let base = round?.frame else { return false }
        for f in await deps.frames.frames(after: max(base.seq, seqBefore)) where f.capturedAt >= report.startedAt {
            if let a = base.windowCount, let b = f.windowCount, a != b { return true }
            if let a = base.frontApp, let b = f.frontApp, a.pid != b.pid { return true }
            if let c = f.changed, Double(c.area) >= limits.bigChangeShare * Double(max(1, f.width * f.height)) {
                return true
            }
        }
        return false
    }

    func listPlanned(_ stepID: Int, _ line: ParsedLine, _ report: RunReport) {
        let refused: Bool
        if case .deny = report.decision { refused = true } else { refused = false }
        if refused, job?.request.mode == .guide {
            // Guide mode never acts; the model hears why and shows it instead.
            job?.feedback.append(LoopText.notInGuide(line.canonical))
        }
        if line.command.isShow, !refused {
            emit(.draw(DrawOp.shown(line, frame: round?.frame, table: round?.table, pid: round?.target?.pid)))
            round?.shown += 1
        }
        guard !line.command.isShow, job?.request.mode == .dryRun else { return }
        plannedSteps.append(PlannedStep(text: StepText.of(line), asksFirst: report.wouldAsk, refused: refused))
        let status: StepUpdate.Status = refused ? .skipped : report.wouldAsk ? .confirming : .pending
        emit(.step(StepUpdate(id: stepID, text: StepText.of(line), status: status)))
    }
}
