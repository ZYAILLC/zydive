import Foundation

/// Why guide mode went on to the next round.
public enum GuideAdvance: Hashable, Sendable {
    /// The screen changed: the user did something.
    case screen(GuideChange)
    /// The user pressed Next.
    case next
    /// Nobody did anything for `EngineLimits.guideWaitLimit` seconds.
    case waitedTooLong
}

/// Guide mode's bookkeeping: the step rows the island lists, built from the
/// model's `plan` and `task done N` lines, and the wait for the user.
///
/// Row ids are positions from 1: steps finished under an earlier plan
/// first, then the current plan. A plan written again replaces the steps
/// still to do and keeps the finished ones.
struct GuideProgress: Sendable {
    /// Steps finished under an earlier plan.
    private(set) var archived: [String] = []
    /// The plan as the last round left it.
    private(set) var plan: [PlanStep] = []
    /// The rows as last sent to the island.
    private(set) var sent: [StepUpdate] = []
    /// The loop waits for the user to do the step shown.
    var waiting = false
    /// Why the last wait ended.
    var advancedBy: GuideAdvance?
    /// Waits that ended because the screen changed or the user pressed Next.
    private(set) var advances = 0

    /// The model wrote a new plan: the steps finished under the old one
    /// stay listed above it.
    mutating func replacing(_ old: [PlanStep]) {
        archived += old.filter(\.done).map(\.text)
    }

    /// Takes the plan after a round. Returns the row updates the island has
    /// not seen yet.
    mutating func take(_ steps: [PlanStep]) -> [StepUpdate] {
        plan = steps
        return rowUpdates()
    }

    mutating func advanced(by why: GuideAdvance) {
        advancedBy = why
        if why != .waitedTooLong { advances += 1 }
    }

    /// The user finished the current step (pressed Next): it is marked
    /// done in `steps`, the plan the model numbers. Returns the step, nil
    /// when there is none.
    static func finishCurrent(_ steps: inout [PlanStep]) -> (number: Int, text: String)? {
        guard let i = steps.firstIndex(where: { !$0.done }) else { return nil }
        steps[i] = PlanStep(steps[i].text, done: true)
        return (i + 1, steps[i].text)
    }

    /// The step the user is on: its number in the current plan (what
    /// `task done N` names) and its text. Nil without a plan, or when every
    /// step is done.
    var current: (number: Int, text: String)? {
        guard let i = plan.firstIndex(where: { !$0.done }) else { return nil }
        return (i + 1, plan[i].text)
    }

    /// Every row: finished, the current one, the ones still to come.
    var rows: [StepUpdate] {
        let all = archived.map { PlanStep($0, done: true) } + plan
        let active = all.firstIndex { !$0.done }
        return all.enumerated().map { i, step in
            let status: StepUpdate.Status = step.done ? .done : (i == active ? .active : .pending)
            return StepUpdate(id: i + 1, text: step.text, status: status)
        }
    }

    /// Rows that differ from what was sent; rows that are no longer in the
    /// list go as skipped.
    private mutating func rowUpdates() -> [StepUpdate] {
        let now = rows
        var out: [StepUpdate] = []
        for (i, row) in now.enumerated() where i >= sent.count || sent[i] != row {
            out.append(row)
        }
        var next = now
        if sent.count > now.count {
            for old in sent[now.count...] {
                let gone = StepUpdate(id: old.id, text: old.text, status: .skipped)
                if old != gone { out.append(gone) }
                next.append(gone)
            }
        }
        sent = next
        return out
    }
}
