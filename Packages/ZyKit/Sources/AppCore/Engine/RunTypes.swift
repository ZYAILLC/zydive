import Foundation

/// What the runner needs to know about where a line comes from and what it
/// acts on. Built by the task loop for model lines, and by the MCP server,
/// Antigravity hosting and the realtime session for theirs.
public struct RunContext: Sendable {
    public var origin: RequestOrigin
    public var mode: RunMode
    /// The process the line acts on; nil when unknown (only `open` can then run).
    public var target: TargetProcess?
    /// The app the line goes to, as the frame showed it.
    public var app: AppRef?
    /// The frame and element table the line was planned on.
    public var frame: Frame?
    public var table: ElementTable?
    /// The user's own words for this task (never text a model wrote).
    public var taskText: String
    /// Whether `taskText` counts as the user's words for the site check;
    /// nil follows the origin (`RequestOrigin.speaksForUser`).
    public var taskTextIsUsers: Bool?
    /// The latest lines that ran, for the offline word check.
    public var recentActions: [String]
    public var round: Int
    /// Keys and buttons earlier lines of this round hold (not yet run).
    public var plannedHeld: Set<String>
    /// The element number this round's `focus #N` / `press #N` gave keyboard
    /// focus, after the runner saw the focus arrive there; forgotten after
    /// any later line that may move the focus.
    public var focusSetThisRound: Int?
    /// In takeover mode keys go to the app in front: the app they must go
    /// to (the one `open` started, or the round's app). Nil: not checked.
    public var keysGoTo: AppExpectation?
    /// Every line that acts asks the user first, even one the safety rules
    /// let run (only letting go of keys and buttons does not). On for every
    /// origin that is not the user (`RequestOrigin.isExternal`) unless the
    /// caller already asks the user about each line itself (the MCP
    /// server's own confirmation).
    public var confirmEveryAction: Bool {
        get { confirmOverride ?? origin.isExternal }
        set { confirmOverride = newValue }
    }
    /// Set by a caller that asks about each line itself; nil follows the origin.
    private var confirmOverride: Bool?

    /// - Parameter confirmEveryAction: nil follows the origin.
    public init(
        origin: RequestOrigin = .user, mode: RunMode, target: TargetProcess? = nil, app: AppRef? = nil,
        frame: Frame? = nil, table: ElementTable? = nil, taskText: String = "", recentActions: [String] = [],
        round: Int = 0, plannedHeld: Set<String> = [], focusSetThisRound: Int? = nil, keysGoTo: AppExpectation? = nil,
        confirmEveryAction: Bool? = nil, taskTextIsUsers: Bool? = nil
    ) {
        confirmOverride = confirmEveryAction
        self.taskTextIsUsers = taskTextIsUsers
        self.origin = origin
        self.mode = mode
        self.target = target
        self.app = app
        self.frame = frame
        self.table = table
        self.taskText = taskText
        self.recentActions = recentActions
        self.round = round
        self.plannedHeld = plannedHeld
        self.focusSetThisRound = focusSetThisRound
        self.keysGoTo = keysGoTo
    }
}

/// What the runner tells its caller while a line waits for the user.
public enum RunnerNote: Sendable {
    /// The line asks first; the confirmation is shown now.
    case confirming(ConfirmRequest)
    /// The user answered (or did not, in time).
    case answered(ConfirmAnswer)
}

/// How one line went through the runner.
public struct RunReport: Sendable {
    public let line: ParsedLine
    public let result: ActionResult
    /// The gate's final decision; nil when the line never reached the gate
    /// (stopped, already ran).
    public let decision: Decision?
    /// The gate step that decided.
    public let step: GateStep?
    /// Which rule or judge decided, for logs.
    public let source: String?
    /// What the confirmation was about, when the line asked.
    public let kind: RiskKind?
    /// The user's answer, when the line asked.
    public let answer: ConfirmAnswer?
    /// Dry run and guide: the line would ask first.
    public let wouldAsk: Bool
    /// Input reached the backend.
    public let sent: Bool
    /// `SessionClock` seconds: start, assessment done, end.
    public let startedAt: Double
    public let assessedAt: Double?
    public let finishedAt: Double
    /// Seconds spent waiting for the user's answer.
    public let userWait: Double

    /// The backend acted and reported success.
    public var performed: Bool { sent && result.ok }
}

/// The process `open` hands to the backend when the round has no target:
/// Launch Services does the work, no app receives input.
extension TargetProcess {
    static let launchServices = TargetProcess(pid: -1, startedAt: Date.distantPast, bundleID: nil)
}
