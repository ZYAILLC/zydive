import Foundation

/// Guide mode: the model shows one step at a time and the user does it.
///
/// A guide round sends the screenshot to the model, which answers with a
/// plan, drawings and words (acting lines are refused by the safety gate's
/// mode step and never reach the input backend). Then the loop waits:
/// - until the screen shows the user did something (another app in front,
///   a window opened or closed, the app's controls or values changed, a
///   large picture change outside areas that keep moving), then for it to
///   keep still, and plans the next step on the new screen;
/// - or until the user presses Next, which counts the current step done;
/// - or until the user says something more, or stops.
/// The drawings of the old step are cleared before the next round. The
/// guide ends when the model writes `done`, or after `guideWaitLimit`
/// seconds without the user doing anything. Waiting counts as time spent
/// waiting for the user, not as working time.
extension TaskEngine {
    /// After a guide round: show the steps, then wait for the user.
    func guideAfterRound(_ r: RoundState) async -> RoundEnd {
        guard let j = job else { return .interrupted }
        sendGuideRows()
        if let summary = r.done { return .finish(.done, .answered, nil, summary) }
        // The user answered a question: plan again with the answer.
        if r.answered { return .next }
        guard r.shown > 0 || r.verbs.contains("say") else {
            // Nothing reached the user: every line was refused, or the reply
            // only asked to look closer. The model hears why at once; the
            // no-progress limit ends a guide that keeps doing this.
            if j.feedback.isEmpty { job?.feedback.append(GuideText.nothingShown) }
            job?.noProgress += 1
            return .next
        }
        job?.noProgress = 0
        guard let why = await waitForGuideStep(r, job: j.id) else { return .interrupted }
        guard job?.id == j.id, job?.ended == false else { return .interrupted }
        emit(.draw(DrawOp(line: "clear", command: .clearDrawings)))
        switch why {
        case .waitedTooLong:
            return .finish(.done, .answered, nil, nil)
        case .next:
            var steps = job?.steps ?? []
            let step = GuideProgress.finishCurrent(&steps)
            job?.steps = steps
            sendGuideRows()
            job?.feedback.append(GuideText.nextPressed(step: step))
        case .screen(let change):
            let step = job?.guide.current
            job?.feedback.append(GuideText.screenChanged(change, step: step))
            if let log = deps.log { Task { await log.event("guide_screen_changed", ["change": change.rawValue]) } }
        }
        return .next
    }

    /// The user pressed Next while a step waits for them: the step counts as
    /// done and the next one is planned. Ignored while the model is still
    /// writing, and in every other mode.
    public func nextGuideStep() {
        guard let j = job, !j.ended, j.request.mode == .guide, j.guide.waiting else { return }
        guideAdvanced(.next, job: j.id)
    }

    /// Whether a guide step waits for the user now.
    public var guideWaiting: Bool { job.map { !$0.ended && $0.guide.waiting } ?? false }

    /// Sends the island the step rows it has not seen yet.
    func sendGuideRows() {
        guard let steps = job?.steps else { return }
        guard let updates = job?.guide.take(steps) else { return }
        for u in updates { emit(.step(u)) }
    }

    /// Waits until the user did the step, pressed Next, or waited too long.
    /// Nil when the round was cut instead (a stop, something the user said).
    func waitForGuideStep(_ r: RoundState, job id: UInt64) async -> GuideAdvance? {
        let watch = GuideScreenWatch(frames: deps.frames, elements: deps.elements, clock: deps.clock, rule: limits.guide)
        let clock = deps.clock
        let limit = limits.guideWaitLimit
        let base = r.frame
        let table = r.table
        job?.guide.advancedBy = nil
        job?.guide.waiting = true
        let watcher = Task { [weak self] in
            guard let change = await watch.wait(base: base, table: table) else { return }
            await self?.guideAdvanced(.screen(change), job: id)
        }
        let timer = Task { [weak self] in
            do { try await clock.sleep(seconds: limit) } catch { return }
            await self?.guideAdvanced(.waitedTooLong, job: id)
        }
        defer {
            watcher.cancel()
            timer.cancel()
        }
        let t0 = clock.now()
        var outcome: GuideAdvance?
        while job?.id == id, job?.ended == false, !Task.isCancelled {
            if let why = job?.guide.advancedBy {
                outcome = why
                break
            }
            guard case .resume = await waitForUser() else { break }
        }
        job?.guide.waiting = false
        job?.userWait += clock.now() - t0
        return outcome
    }

    /// The screen changed, Next was pressed, or the wait ran out.
    func guideAdvanced(_ why: GuideAdvance, job id: UInt64) {
        guard job?.id == id, job?.ended == false, job?.guide.waiting == true, job?.guide.advancedBy == nil else {
            return
        }
        job?.guide.advanced(by: why)
        signal(.resume)
    }
}
