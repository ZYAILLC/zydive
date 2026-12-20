import Foundation

/// Limits and thresholds of the task loop. The defaults are starting values
/// to be tuned with real runs; every wait and timeout is in `SessionClock`
/// seconds, so tests drive them with a manual clock.
public struct EngineLimits: Hashable, Sendable {
    /// Planning rounds per task (the count starts again when the user continues).
    public var maxRounds = 30
    /// Working time per task, without the time spent waiting for the user.
    public var maxActiveSeconds: Double = 300
    /// Rounds in a row without progress (no screen change, no new note, no
    /// newly finished step) before the task stops.
    public var noProgressRounds = 3
    /// Seconds from the request to the first streamed text.
    public var firstTokenTimeout: Double = 20
    /// Seconds from the request to the end of the reply.
    public var requestTimeout: Double = 60
    /// Screen-changing commands carried out per round (drawing excluded).
    public var maxScreenChangingPerRound = 6
    /// Valid command lines read from one reply before the request is cut
    /// (the reply is also cut at `done`).
    public var maxLinesPerReply = 12
    /// Seconds to wait for the screen to react after the last action of a round.
    public var settleTimeout: Double = 1.5
    /// After the screen reacted, seconds without a further change before the
    /// next round is planned (a page that is loading keeps changing), and
    /// the most to wait for that.
    public var quietAfterChange: Double = 0.3
    public var quietTimeout: Double = 1.5
    /// When no frame showed a change after an action: seconds to wait for
    /// the next frame before the elements are compared with those the round
    /// was planned on.
    public var elementsReactionWait: Double = 1.5
    /// A frame older than this (milliseconds) is stale when the screen
    /// changed near the command's point since.
    public var staleMs: Double = 1500
    /// Pixels around a command's point that count for the stale check.
    public var staleRadius = 48
    /// Seconds capture may be held before the task pauses.
    public var heldPauseAfter: Double = 30
    /// Seconds to wait for the element table of a frame.
    public var elementWait: Double = 0.2
    /// Seconds to wait, after a pause, for a frame captured after it (capture
    /// sends one at least every 2 s).
    public var freshFrameWait: Double = 2.5
    /// Seconds to wait for the very first frame of a task.
    public var firstFrameTimeout: Double = 10
    /// Share of the frame that changed after an action for it to count as a
    /// big change (the rest of the round's clicks and keys are dropped).
    public var bigChangeShare = 0.5
    /// Share of the frame that changed without our doing, while the model
    /// still writes, for the plan to be checked again.
    public var unexpectedChangeShare = 0.02
    /// Seconds after our own action during which a change is ours.
    public var ownActionQuiet: Double = 1.0
    /// A completion check below this keeps the task going.
    public var doneThreshold = 0.5
    /// Seconds to wait for the completion check.
    public var doneJudgeTimeout: Double = 5
    /// After a round that acted without `done`, the next round's planning
    /// runs beside a completion check; at or above this score the task ends
    /// at once (when nothing of the new round ran yet).
    public var earlyDoneThreshold = 0.8
    /// The early completion check is used only while the judge answers
    /// faster than this many seconds. Zero turns it off.
    public var earlyDoneMaxLatency: Double = 1.0
    /// Seconds to wait for the plan check after an unexpected change.
    public var planJudgeTimeout: Double = 2
    /// A plan check below this plans again.
    public var planThreshold = 0.5
    /// Refusals by a hard rule in one task before it stops.
    public var hardDenyStops = 2
    /// Failed actions in a row before the task stops.
    public var failureStops = 3
    /// Failed model requests in a row (with nothing carried out in between)
    /// before the task stops.
    public var modelErrorStops = 2
    /// Guide mode: when a change on screen means the user did the step.
    public var guide = GuideChangeRule()
    /// Guide mode: seconds a step may wait for the user before the guide
    /// ends (the steps so far stay listed).
    public var guideWaitLimit: Double = 900

    public init() {}
}
