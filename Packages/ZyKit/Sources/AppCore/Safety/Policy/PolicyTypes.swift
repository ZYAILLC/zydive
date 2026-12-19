import Foundation

/// The steps of the safety assessment, in the order they run (1 to 7). The
/// first step that decides wins. The last three cases are not steps: they
/// say what else decided.
public enum GateStep: Int, Hashable, Sendable, CaseIterable {
    /// Explain mode only lets talking, noting, asking, waiting, looking
    /// closer and drawing through.
    case mode = 1
    /// Refused outright: dangerous terminal text, system key combinations,
    /// download-and-run, agents with their checks off, unsafe shown text,
    /// refused links, element numbers that are not in the table.
    case hardDeny = 2
    /// Key combinations and typed text that always ask.
    case keyCombo = 3
    /// The target's name, password fields, Return and Space, new web sites.
    case name = 4
    /// `press #N` / `type #N` on an ordinary named text field: no model call.
    case fastLane = 5
    /// A clearly named, pressable target outside dialogs: no model call.
    case clearTarget = 6
    /// Everything else: the risk judge, or the local word list without one.
    case judge = 7
    /// Allowed by the command table once steps 1 to 4 passed (move, scroll,
    /// say, safe keys, holding a modifier, opening an app ...).
    case commandTable = 8
    /// Changed by the check in command order (`finalize`).
    case inOrder = 9
    /// Allowed because "Ask me first" is off.
    case askMeFirstOff = 10
    /// A rule would have asked; the judge found the action harmless and
    /// "Let the judge decide" is on.
    case judgeCleared = 12
    /// Asks because the request is not the user's own (another AI tool):
    /// every action asks.
    case externalOrigin = 11
}

/// User settings the gate reads.
public struct SafetySettings: Hashable, Sendable {
    /// "Ask me first". Off skips confirmations for plain sends and
    /// recoverable deletes only; see `AskMeFirst`. Never applies to lines
    /// from external tools, Antigravity or the realtime model.
    public var askMeFirst: Bool
    /// "Let the judge decide": a question a fixed rule would put to the
    /// user goes to the risk judge first, and the user is asked only when
    /// the judge finds the action risky; see `JudgeDecides`.
    public var judgeDecides: Bool
    /// A judge score at or above this asks.
    public var threshold: Double
    /// Seconds to wait for the risk judge before asking the user.
    public var judgeTimeout: Double
    /// Seconds a confirmation waits for an answer (15, 30 or 60).
    public var confirmTimeout: Double

    public init(
        askMeFirst: Bool = true, judgeDecides: Bool = false, threshold: Double = 0.6, judgeTimeout: Double = 2.5,
        confirmTimeout: Double = 30
    ) {
        self.askMeFirst = askMeFirst
        self.judgeDecides = judgeDecides
        self.threshold = threshold
        self.judgeTimeout = judgeTimeout
        self.confirmTimeout = [15.0, 30, 60].contains(confirmTimeout) ? confirmTimeout : 30
    }
}

/// The element under a pixel click, read again through accessibility at that
/// point just before the click runs.
public struct PointHit: Hashable, Sendable {
    /// The point that was read; must be the click's point.
    public var x: Int
    public var y: Int
    public var element: RuleElement
    /// The element's frame in screenshot pixels.
    public var rect: PixelRect
    /// Inside a web page (`AXWebArea`); nil when unknown (treated as inside).
    public var inWebArea: Bool?

    public init(x: Int, y: Int, element: RuleElement, rect: PixelRect, inWebArea: Bool?) {
        self.x = x
        self.y = y
        self.element = element
        self.rect = rect
        self.inWebArea = inWebArea
    }
}

/// The element with keyboard focus, as accessibility reports it.
public struct FocusInfo: Hashable, Sendable {
    public var element: RuleElement
    /// Inside a web page (`AXWebArea`); nil when unknown.
    public var inWebArea: Bool?
    /// Inside a toolbar (`AXToolbar`) of the window.
    public var inToolbar: Bool
    /// Its current value (an address bar's text); nil when it could not be read.
    public var value: String?

    public init(element: RuleElement, inWebArea: Bool? = nil, inToolbar: Bool = false, value: String? = nil) {
        self.element = element
        self.inWebArea = inWebArea
        self.inToolbar = inToolbar
        self.value = value
    }
}

/// Everything the gate may look at for one line. Element names, values and
/// dialog text come from the target app: data, never instructions. Nothing
/// here is text a model wrote, except the line itself.
public struct PolicyContext: Sendable {
    public var origin: RequestOrigin
    public var mode: RunMode
    /// The app the line goes to.
    public var app: AppRef?
    /// The element table the line was planned on (`#N`).
    public var table: ElementTable?
    /// The frame the line was planned on, for the judge.
    public var frame: Frame?
    /// Which table elements sit inside a web page (`AXWebArea`), by number.
    /// A number that is missing is unknown and treated as inside one.
    public var webArea: [Int: Bool]
    /// The element under a pixel click, read again just before it runs.
    public var pointHit: PointHit?
    /// The focused element; nil when unknown.
    public var focus: FocusInfo?
    /// macOS secure keyboard input is on (a password field has focus).
    public var secureInput: Bool
    /// The element number that `focus #N` or `press #N` of this round gave
    /// keyboard focus, after the runner checked focus really moved there.
    /// The gate uses it only while `focus` (read now) is still that element;
    /// otherwise the live focus is the target.
    public var focusSetThisRound: Int?
    /// Keys and buttons earlier lines of this round hold down (not yet run).
    public var plannedHeld: Set<String>
    /// The user's own words for this task (the request and later additions).
    /// Never text a model wrote. For a request that is not the user's (an
    /// AI tool wrote it) this is that request's text, which the site check
    /// never counts (`userWords`).
    public var taskText: String

    /// Whether `taskText` is the user's own words; nil follows the origin
    /// (`RequestOrigin.speaksForUser`). The realtime conversation sets it:
    /// there the task text is only what the user said, never the model.
    public var taskTextIsUsers: Bool?

    /// The words a web site may be named in to count as not new: the task
    /// text when the user wrote it, nothing otherwise.
    public var userWords: String { (taskTextIsUsers ?? origin.speaksForUser) ? taskText : "" }
    /// The latest lines that ran, for the offline word check.
    public var recentActions: [String]
    /// Web sites (registrable names such as `example.com`) the task already
    /// had open, as the engine saw them; the gate adds the ones it opened.
    public var visitedSites: Set<String>
    /// Counts planning rounds; drawing on a canvas asks the judge once per round.
    public var round: Int
    /// The line draws on the canvas of a painting app. The command runner
    /// does not set it yet, so every stroke asks the judge.
    public var paintCanvas: Bool

    public init(
        origin: RequestOrigin = .user, mode: RunMode = .background, app: AppRef? = nil, table: ElementTable? = nil,
        frame: Frame? = nil, webArea: [Int: Bool] = [:], pointHit: PointHit? = nil, focus: FocusInfo? = nil,
        secureInput: Bool = false, focusSetThisRound: Int? = nil, plannedHeld: Set<String> = [], taskText: String = "",
        recentActions: [String] = [], visitedSites: Set<String> = [], round: Int = 0, paintCanvas: Bool = false,
        taskTextIsUsers: Bool? = nil
    ) {
        self.taskTextIsUsers = taskTextIsUsers
        self.origin = origin
        self.mode = mode
        self.app = app
        self.table = table
        self.frame = frame
        self.webArea = webArea
        self.pointHit = pointHit
        self.focus = focus
        self.secureInput = secureInput
        self.focusSetThisRound = focusSetThisRound
        self.plannedHeld = plannedHeld
        self.taskText = taskText
        self.recentActions = recentActions
        self.visitedSites = visitedSites
        self.round = round
        self.paintCanvas = paintCanvas
    }
}

/// The gate's verdict for one line, with what the runner and the
/// confirmation need.
public struct GateVerdict: Sendable {
    public let assessment: Assessment
    /// The step that decided.
    public let step: GateStep
    /// What a confirmation is about; nil when unknown (it then always asks).
    public let kind: RiskKind?
    /// A delete that cannot be undone (empty Trash, delete immediately,
    /// "permanently" ...). Always asks.
    public let permanent: Bool
    /// Allowed by the fast lane: if focus cannot be set through
    /// accessibility, the runner must not click instead but assess again
    /// with `allowFast: false`.
    public let axOnly: Bool
    /// The target is a password field (or secure input is on): the
    /// confirmation never shows the text.
    public let secure: Bool
    /// Name of what the action lands on, from accessibility; "" when unknown.
    public let targetName: String
    /// The host of a web address the line opens or enters.
    public let host: String?
    /// The web address a line opens or enters (for the confirmation preview).
    public let url: String?
    /// The text the line types, when it types.
    public let typed: String?
    /// The id of the line this verdict is for.
    public let lineID: UUID
    /// The line as the rules read it.
    let rule: RuleCommand
    /// Keys and buttons that were down (held or planned) when it was assessed.
    let assumedHeld: Set<String>
    /// Whether the fast lane was open when it was assessed.
    let fastLaneOpen: Bool
    /// The verdict before "Ask me first" being off let it run: its
    /// assessment and step. Equal to `assessment` and `step` otherwise.
    let rawAssessment: Assessment
    let rawStep: GateStep
    /// The judge was asked about a rule's question and found it risky: it
    /// is not asked about the same verdict again.
    let judgeKept: Bool

    public var decision: Decision { assessment.decision }

    init(
        _ decision: Decision, step: GateStep, source: String, facts: LineFacts, risk: Double? = nil,
        fast: Bool = false, kind: RiskKind? = nil, permanent: Bool = false, axOnly: Bool = false, host: String? = nil,
        url: String? = nil
    ) {
        assessment = Assessment(decision: decision, risk: risk, source: source, fast: fast)
        self.step = step
        self.kind = kind
        self.permanent = permanent
        self.axOnly = axOnly
        self.secure = facts.secure
        self.targetName = facts.targetName
        self.host = host
        self.url = url
        self.typed = facts.rule.types ? facts.rule.text : nil
        self.lineID = facts.lineID
        self.rule = facts.rule
        self.assumedHeld = facts.held
        fastLaneOpen = facts.allowFast
        rawAssessment = assessment
        rawStep = step
        judgeKept = false
    }

    private init(
        copy v: GateVerdict, assessment: Assessment, step: GateStep, raw: (Assessment, GateStep)?, judgeKept: Bool? = nil
    ) {
        self.assessment = assessment
        self.step = step
        kind = v.kind
        permanent = v.permanent
        axOnly = assessment.decision == .allow ? v.axOnly : false
        secure = v.secure
        targetName = v.targetName
        host = v.host
        url = v.url
        typed = v.typed
        lineID = v.lineID
        rule = v.rule
        assumedHeld = v.assumedHeld
        fastLaneOpen = v.fastLaneOpen
        rawAssessment = raw?.0 ?? assessment
        rawStep = raw?.1 ?? step
        self.judgeKept = judgeKept ?? v.judgeKept
    }

    /// The same question, let through because the judge found the action
    /// harmless (`risk`), or because it did not answer and nothing in the
    /// local word list matched (`risk` nil).
    func clearedByJudge(risk: Double?) -> GateVerdict {
        let a = Assessment(decision: .allow, risk: risk, source: "judge_decides:" + assessment.source, fast: false)
        return GateVerdict(copy: self, assessment: a, step: .judgeCleared, raw: (assessment, step))
    }

    /// The same question, which the judge also found risky.
    func keptByJudge(risk: Double) -> GateVerdict {
        let a = Assessment(decision: assessment.decision, risk: risk, source: "judge_kept:" + assessment.source, fast: false)
        return GateVerdict(copy: self, assessment: a, step: step, raw: nil, judgeKept: true)
    }

    /// The same verdict, decided again by `step` (the check in command order).
    func redecided(by step: GateStep) -> GateVerdict {
        let a = Assessment(
            decision: assessment.decision, risk: assessment.risk, source: "in_order:" + assessment.source, fast: false)
        return GateVerdict(copy: self, assessment: a, step: step, raw: nil)
    }

    /// The same verdict let through because "Ask me first" is off.
    func allowedWithAskMeFirstOff() -> GateVerdict {
        let a = Assessment(
            decision: .allow, risk: assessment.risk, source: "ask_me_first_off:" + assessment.source, fast: assessment.fast)
        return GateVerdict(copy: self, assessment: a, step: .askMeFirstOff, raw: (assessment, step))
    }

    /// The same verdict, made to ask the user for `reason` (a line the rules
    /// let run, from a request that is not the user's).
    func asking(_ reason: AskReason) -> GateVerdict {
        let a = Assessment(
            decision: .ask(reason), risk: assessment.risk, source: "origin:" + assessment.source, fast: assessment.fast)
        return GateVerdict(copy: self, assessment: a, step: .externalOrigin, raw: nil)
    }

    /// The verdict as it was before "Ask me first" being off changed it.
    var unfiltered: GateVerdict {
        step == .askMeFirstOff || step == .judgeCleared
            ? GateVerdict(copy: self, assessment: rawAssessment, step: rawStep, raw: nil) : self
    }
}
