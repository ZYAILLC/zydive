// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

extension TaskEngine {
    // MARK: after the round

    func afterRound(_ r: RoundState) async -> RoundEnd {
        guard let j = job else { return .interrupted }
        let mode = j.request.mode
        // A dry run plans once; guide mode shows a step and waits for the
        // user to do it.
        if mode == .dryRun { return .finish(.done, .planned, nil, r.done) }
        if mode == .guide { return await guideAfterRound(r) }
        guard mode.performsInput else { return .finish(.done, .answered, nil, r.done) }

        job?.actedWithoutDone = r.acted && r.done == nil

        // Wait for the screen to react to the round's last action.
        var reacted = true
        if let last = r.lastAction {
            reacted =
                await deps.frames.waitForChange(afterSeq: last.frameSeq, since: last.at, timeout: limits.settleTimeout)
                != nil
            // Let a page that is loading finish before it is looked at.
            if reacted {
                await deps.frames.waitForQuiet(limits.quietAfterChange, timeout: limits.quietTimeout)
                // The elements too: their table was read when the frame came in.
                if let frame = await deps.frames.latest { await deps.elements?.reread(frame) }
            } else if let before = r.table, last.line.command.expectsReaction {
                reacted = await elementsChanged(since: before, afterSeq: last.frameSeq)
            }
        }
        let screenChanged = await deps.frames.change(afterSeq: r.frame.seq) != nil

        if let summary = r.done {
            if let verdict = await verifyDone(summary, round: r, reacted: reacted) { return verdict }
        } else if r.answered {
            return .next
        } else if r.verbs.contains("say"), r.verbs.isSubset(of: ["say", "note", "task", "plan"]) {
            // The model needs the user: wait for an answer and go on with it.
            move(.asking)
            let t0 = deps.clock.now()
            let got = await waitForUser()
            job?.userWait += deps.clock.now() - t0
            guard case .text(let answer) = got, job?.ended == false else { return .interrupted }
            job?.followUps.append(answer)
            move(.working)
            return .next
        } else if !reacted, let last = r.lastAction, last.line.command.expectsReaction {
            job?.feedback.append(LoopText.noVisibleChange(last.line.canonical))
            emit(.notice(.noVisibleChange))
        }

        switch job?.repeats.endRound(screenChanged: screenChanged) {
        case .stuck?:
            return .finish(.failed, .repeating, nil, nil)
        case .warn(let lines)?:
            job?.feedback.append(LoopText.repeated(lines))
        default:
            break
        }
        if screenChanged || r.progress {
            job?.noProgress = 0
        } else {
            job?.noProgress += 1
        }
        return .next
    }

    /// The completion check. Returns how the task ends, or nil to go on
    /// (the reason is in the feedback).
    /// No frame showed a change after an action: whether the app's elements
    /// are other than the round was planned on. A browser can load a new
    /// page without the capture reporting changed pixels in time; its
    /// elements then tell. Waits for the next frame first (capture sends one
    /// at least every heartbeat), so the screenshot planned on next is as
    /// new as the elements.
    func elementsChanged(since before: ElementTable, afterSeq seq: UInt32) async -> Bool {
        guard let elements = deps.elements else { return false }
        let end = deps.clock.now() + limits.elementsReactionWait
        var version = await deps.frames.version
        while await deps.frames.latestSeq <= seq {
            let left = end - deps.clock.now()
            if Task.isCancelled { return false }
            if left <= 0 { break }  // no newer frame: the elements are compared all the same
            version = await deps.frames.waitForUpdate(after: version, timeout: left)
        }
        guard let frame = await deps.frames.latest else { return false }
        await elements.reread(frame)
        let now = await elements.waitFor(seq: frame.seq, width: frame.width, height: frame.height, timeout: 0)
        return now.map { $0.id != before.id } ?? false
    }

    func verifyDone(_ summary: String, round r: RoundState, reacted: Bool) async -> RoundEnd? {
        guard let j = job else { return nil }
        // 1. The round's last action changed nothing on screen.
        if r.lastAction != nil, !reacted {
            job?.feedback.append(LoopText.doneNoChange)
            return nil
        }
        // 2. In takeover mode the app `open` started must be in front.
        if j.request.mode == .takeover, let opened = j.opened {
            var front = await deps.probe?.frontApp()
            if front == nil { front = await deps.frames.latest?.frontApp }
            if let front, !opened.matches(front) {
                job?.feedback.append(LoopText.doneNotInFront(opened.name))
                return nil
            }
        }
        // 5. A read-only task (nothing was done) needs no check.
        if j.actions == 0 { return .finish(.done, .done, nil, summary) }
        // 3. Ask the judge whether the result shows.
        guard let judge = deps.judge else {
            return deps.trustsDone ? .finish(.done, .done, nil, summary) : .finish(.unverified, .unverified, nil, summary)
        }
        let frame = await deps.frames.latest
        var table: ElementTable?
        if let frame {
            table = await deps.elements?.waitFor(
                seq: frame.seq, width: frame.width, height: frame.height, timeout: limits.elementWait)
        }
        let goal = ([j.request.text] + j.followUps).joined(separator: "\n") + "\nExpected effect: " + summary
        let asked = deps.clock.now()
        let outcome = await JudgeCall.ask(
            judge, .done(goal: goal), context: JudgeContext(frame: frame, table: table, targetPoint: nil),
            timeout: limits.doneJudgeTimeout, clock: deps.clock)
        job?.judgeLatency = deps.clock.now() - asked
        guard case .answer(let a) = outcome else {
            // 4. No verdict: the action may well have worked; do not redo it.
            return .finish(.unverified, .unverified, nil, summary)
        }
        if a.score < limits.doneThreshold {
            job?.feedback.append(LoopText.doneNotSeen(a.score))
            return nil
        }
        return .finish(.done, .done, nil, summary)
    }

    // MARK: unexpected changes

    /// While the model still writes, a change on screen that we did not
    /// cause (a new window, another app in front, more than 2% of the frame,
    /// not an area that keeps moving) asks the judge whether the plan still
    /// fits; without a judge, or with a low or missing answer, the round is
    /// planned again.
    func watchUnexpectedChanges(base: Frame, requestAt: Double) async {
        let frames = deps.frames
        var version = await frames.version
        var checked = base.seq
        var previous: Frame? = base
        while !Task.isCancelled {
            version = await frames.waitForUpdate(after: version, timeout: nil)
            if Task.isCancelled { return }
            guard let r = round, !r.readerDone, r.abort == nil else { return }
            for f in await frames.frames(after: checked) {
                defer {
                    checked = f.seq
                    previous = f
                }
                guard f.capturedAt > requestAt, round?.inFlight != true else { continue }
                if let last = job?.lastActionAt, f.capturedAt - last < limits.ownActionQuiet { continue }
                guard unexpected(f, base: base, previous: previous) else { continue }
                if await planStillFits(f) { continue }
                guard round?.readerDone == false, !Task.isCancelled else { return }
                job?.feedback.append(LoopText.unexpectedChange)
                abortRound(.replan)
                return
            }
        }
    }

    func unexpected(_ f: Frame, base: Frame, previous: Frame?) -> Bool {
        if let a = base.windowCount, let b = f.windowCount, a != b { return true }
        if let a = base.frontApp, let b = f.frontApp, a.pid != b.pid { return true }
        guard let c = f.changed, !c.isEmpty else { return false }
        guard Double(c.area) > limits.unexpectedChangeShare * Double(max(1, f.width * f.height)) else { return false }
        if let p = previous?.changed, !p.isEmpty, let i = c.intersection(p), 2 * i.area >= c.area {
            return false  // an area that keeps changing (a video, a ticker)
        }
        return true
    }

    func planStillFits(_ frame: Frame) async -> Bool {
        guard let judge = deps.judge, let j = job else { return false }
        let plan = ([j.request.text] + j.followUps + j.recent.suffix(6)).joined(separator: "; ")
        let asked = deps.clock.now()
        let outcome = await JudgeCall.ask(
            judge, .planStillValid(plan: plan), context: JudgeContext(frame: frame, table: nil, targetPoint: nil),
            timeout: limits.planJudgeTimeout, clock: deps.clock)
        job?.judgeLatency = deps.clock.now() - asked
        if case .answer(let a) = outcome { return a.score >= limits.planThreshold }
        return false
    }

    // MARK: early completion

    /// The early completion check runs only with a judge that answers
    /// quickly. Before the judge was ever timed, the first check measures it.
    func earlyDoneAllowed(_ j: LoopJob) -> Bool {
        guard deps.judge != nil, limits.earlyDoneMaxLatency > 0 else { return false }
        return (j.judgeLatency ?? 0) < limits.earlyDoneMaxLatency
    }

    /// Beside the planning of a round that follows actions without `done`:
    /// asks the judge whether the frame already shows the result. A score of
    /// at least `earlyDoneThreshold`, from an answer faster than
    /// `earlyDoneMaxLatency`, ends the task as done, provided nothing of
    /// this round ran or waits for the user yet, and every step the model
    /// planned is marked finished.
    func earlyDoneCheck(round number: Int, frame: Frame, table: ElementTable?) async {
        guard let judge = deps.judge, let j = job else { return }
        let goal = ([j.request.text] + j.followUps).joined(separator: "\n")
        let asked = deps.clock.now()
        let outcome = await JudgeCall.ask(
            judge, .done(goal: goal), context: JudgeContext(frame: frame, table: table, targetPoint: nil),
            timeout: limits.doneJudgeTimeout, clock: deps.clock)
        if Task.isCancelled { return }
        let took = deps.clock.now() - asked
        guard job?.id == j.id, job?.ended == false else { return }
        job?.judgeLatency = took
        guard case .answer(let a) = outcome, a.score >= limits.earlyDoneThreshold, took < limits.earlyDoneMaxLatency
        else { return }
        guard let r = round, r.number == number, !r.settled, r.abort == nil, r.sent == 0, !r.inFlight, !r.acted,
            r.lastAction == nil, r.done == nil, machine.state == .working || machine.state == .starting
        else { return }
        // Steps the model planned and has not marked finished (reading out
        // a price, say) still need its reply: the screen alone cannot show them.
        if let steps = job?.steps, steps.contains(where: { !$0.done }) { return }
        if let log = deps.log { Task { await log.event("early_done", ["round": String(number)]) } }
        abortRound(.finish(.done, .done, nil))
    }

    // MARK: bookkeeping

    func runContext(_ j: LoopJob, _ r: RoundState, line: ParsedLine) -> RunContext {
        var keysGoTo: AppExpectation?
        if j.request.mode == .takeover {
            keysGoTo = j.opened ?? r.frame.frontApp.map(AppExpectation.init)
        }
        return RunContext(
            origin: j.request.origin, mode: j.request.mode, target: r.target, app: r.frame.frontApp, frame: r.frame,
            table: r.table, taskText: ([j.request.text] + j.followUps).joined(separator: "\n"),
            recentActions: Array(j.recent.suffix(4)), round: r.number, plannedHeld: r.plannedHeld,
            focusSetThisRound: r.focusSet, keysGoTo: keysGoTo)
    }

    func nextStep() -> Int {
        job?.stepCounter += 1
        return job?.stepCounter ?? 0
    }

    func record(_ item: RoundItem, _ report: RunReport, seqBefore: UInt32) {
        guard let r = round else { return }
        let t = CommandTiming(
            round: r.number, index: item.line.index, verb: item.line.command.verb, frameAt: r.frame.capturedAt,
            requestAt: r.requestAt, headersAt: nil, firstTokenAt: r.firstTokenAt, lineDoneAt: item.lineDoneAt,
            assessedAt: report.assessedAt, startedAt: report.startedAt,
            executedAt: report.sent ? (report.result.postedAt ?? report.finishedAt) : nil, reactedAt: nil,
            userWait: report.userWait, ok: report.result.ok, failure: report.result.code, decidedBy: report.source,
            frameSeqBefore: seqBefore)
        round?.timings.append(t)
    }

    /// Fills in when the screen reacted, then hands the round's timings to the log.
    func logTimings(_ r: inout RoundState) {
        timings += r.timings
        let log = deps.log
        let list = r.timings
        let frames = deps.frames
        r.timings = []
        guard let log else { return }
        Task {
            for var t in list {
                if let at = t.executedAt, let seq = t.frameSeqBefore {
                    t.reactedAt = await frames.change(afterSeq: seq, since: at)?.capturedAt
                }
                await log.record(t)
            }
        }
    }
}
