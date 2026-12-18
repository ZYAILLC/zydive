// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

// The task loop's own state. Internal to the module: only `TaskEngine` uses it.

/// What the user did while the loop waited for them.
enum LoopSignal: Sendable {
    case resume
    case stop
    case text(String)
}

/// Why the current round was cut short from outside.
enum LoopInterrupt: Sendable {
    case followUp
    case takeover
}

/// Why the rest of a round's lines are dropped.
enum RoundAbort: Sendable {
    /// A line failed: later lines assumed it worked.
    case failed
    /// The screen changed under the plan, or the user answered a question.
    case replan
    /// The reply started over with different lines.
    case diverged
    case pause(PauseReason)
    case finish(TaskState, EndReason, FailureCode?)
}

enum RoundEnd: Sendable {
    case next
    case finish(TaskState, EndReason, FailureCode?, String?)
    case pause(PauseReason)
    case interrupted
    case modelFailed(PlannerFailure, executed: Bool)
}

enum ReaderEnd: Sendable {
    /// The reply ended normally.
    case finished
    /// Reading stopped early: `done`, the line limit, an abort.
    case cut
    case failed(PlannerFailure)
}

struct RoundItem: Sendable {
    let line: ParsedLine
    let assessment: Task<GateVerdict, Never>?
    let lineDoneAt: Double
}

struct LastAction: Sendable {
    let line: ParsedLine
    let at: Double
    /// The newest frame when it started.
    let frameSeq: UInt32
}

enum RequestTimeout: Sendable {
    case firstToken, total
}

struct RoundState: Sendable {
    let number: Int
    let frame: Frame
    let table: ElementTable?
    let target: TargetProcess?
    let requestAt: Double
    var firstTokenAt: Double?
    var timedOut: RequestTimeout?
    var readerDone = false
    var abort: RoundAbort?
    var done: String?
    var answered = false
    var verbs: Set<String> = []
    var screenChanging = 0
    var bigChange = false
    var toldBigChange = false
    var toldTooMany = false
    var lastAction: LastAction?
    var sent = 0
    var acted = false
    var inFlight = false
    /// The line in flight sends keys.
    var inFlightSendsKeys = false
    /// The user allowed the line in flight.
    var inFlightAllowed = false
    var progress = false
    /// Drawings and pointing lines of this round that went to the overlay.
    var shown = 0
    /// The reply and the queue are through: only `afterRound` decides now.
    var settled = false
    var plannedHeld: Set<String> = []
    /// An earlier line of the round may move the keyboard focus.
    var focusMayMove = false
    var focusSet: Int?
    var assessments: [Task<GateVerdict, Never>] = []
    var timings: [CommandTiming] = []

    init(number: Int, frame: Frame, table: ElementTable?, target: TargetProcess?, requestAt: Double) {
        self.number = number
        self.frame = frame
        self.table = table
        self.target = target
        self.requestAt = requestAt
    }
}

struct LoopJob: Sendable {
    let id: UInt64
    var request: TaskRequest
    var ended = false
    var followUps: [String] = []
    var notes: [String] = []
    var steps: [PlanStep] = []
    var executed: [ExecutedCommand] = []
    /// Canonical lines that ran, for the judge and the offline word check.
    var recent: [String] = []
    var feedback: [String] = []
    var hints: [String] = []
    var rounds = 0
    var noProgress = 0
    var hardDenies = 0
    var failuresInRow = 0
    var modelErrorsInRow = 0
    var actions = 0
    var stepCounter = 0
    /// When working time is counted from, and the time spent waiting for the user since.
    var activeBase: Double
    var userWait = 0.0
    /// The app the last `open` started, while it has not yet been seen in
    /// front. Until then, in takeover mode, keys wait for it and `done` is
    /// not accepted.
    var opened: AppExpectation?
    var lastActionAt: Double?
    /// The last round acted and did not write `done`: the next round may
    /// end early when the completion check already sees the result.
    var actedWithoutDone = false
    /// Seconds the judge took for the last completion or plan check; nil
    /// before the first one.
    var judgeLatency: Double?
    /// After a pause: plan only on a frame captured after this.
    var freshAfter: Double?
    var repeats = RepeatGuard()
    /// Guide mode: the steps shown so far and the wait for the user.
    var guide = GuideProgress()

    init(id: UInt64, request: TaskRequest, startedAt: Double) {
        self.id = id
        self.request = request
        activeBase = startedAt
    }
}
