import Foundation

/// Task states, as shown in the island.
public enum TaskState: String, Hashable, Sendable, Codable, CaseIterable {
    case idle
    case listening
    case starting
    case working
    case confirming
    case asking
    case paused
    case done
    /// The model said it finished but the check could not confirm it.
    case unverified
    case failed
    case stopped

    public var isTerminal: Bool {
        switch self {
        case .done, .unverified, .failed, .stopped: true
        default: false
        }
    }

    /// States in which the user's own mouse and keyboard count as taking over.
    /// While confirming, asking or paused the user is expected to use them.
    public var userInputMeansTakeover: Bool {
        self == .starting || self == .working
    }
}

/// One row of the step list in the island.
public struct StepUpdate: Hashable, Sendable {
    public enum Status: String, Hashable, Sendable, Codable {
        case pending, active, done, failed, skipped
        /// Waits for the user's confirmation.
        case confirming
    }

    /// Stable per task; an update with the same id replaces the row.
    public let id: Int
    public let text: String
    public let status: Status
    public let durationMs: Int?

    public init(id: Int, text: String, status: Status, durationMs: Int? = nil) {
        self.id = id
        self.text = text
        self.status = status
        self.durationMs = durationMs
    }
}

/// Why a task paused. The island shows the reason and keeps Stop and
/// Continue clickable; the task waits for one of them.
public enum PauseReason: String, Hashable, Sendable, Codable {
    /// The user used the mouse or keyboard (takeover mode), or worked in
    /// the target app (background mode).
    case userTookOver = "user_took_over"
    /// Screen capture was held for too long (a password field it could not
    /// mask, a never-look app starting, the screen locked).
    case captureHeld = "capture_held"
    /// A confirmation got no answer in time; its line did not run.
    case confirmUnanswered = "confirm_unanswered"
    /// macOS secure input is on (a password field has focus): keys are
    /// hidden from the event tap, so Esc twice and the global shortcuts may
    /// not work. Only the step the user already allowed ran; the island's
    /// Stop button stays clickable.
    case secureInput = "secure_input"
}

/// Things the user should know that are not steps. The UI looks up the text by case.
public enum Notice: Hashable, Sendable {
    case captureHeld(HoldReason)
    case captureResumed
    case quotaExhausted(vendor: String)
    /// The task model could not be used and the task stopped: `.fatal` is a
    /// sign-in or key problem, `.network` a connection that kept failing.
    case modelFailed(vendor: String, PlannerFailure)
    case permissionMissing
    case noVisibleChange
    case tracingEnabled
}

/// A text answer shown as a card (explain mode, read-only tasks).
public struct AnswerCard: Hashable, Sendable {
    public let title: String?
    public let body: String

    public init(title: String?, body: String) {
        self.title = title
        self.body = body
    }
}

/// Where a drawing goes on screen: the frame its line was written for and,
/// for `#N` drawings, the element's rectangle in that frame's pixels.
public struct DrawPlace: Equatable, Sendable {
    /// Screenshot pixels to global points for the frame the line was written on.
    public let mapping: Mapping
    /// The element a `#N` drawing is on, in that frame's pixels.
    public let element: PixelRect?
    /// The process whose window the drawing is on, when known.
    public let pid: pid_t?

    public init(mapping: Mapping, element: PixelRect? = nil, pid: pid_t? = nil) {
        self.mapping = mapping
        self.element = element
        self.pid = pid
    }
}

/// A drawing on the overlay: the canonical line (read aloud, logged), and
/// when the sender knows them, the parsed command and where it goes.
public struct DrawOp: Hashable, Sendable {
    public let line: String
    /// The parsed drawing or pointing command; nil when only the line is known.
    public let command: Command?
    /// Where it goes; nil when the frame is not known (the overlay then
    /// places only what needs no frame: an answer card, `clear`).
    public let place: DrawPlace?

    public init(line: String, command: Command? = nil, place: DrawPlace? = nil) {
        self.line = line
        self.command = command
        self.place = place
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(line)
    }
}

public struct TaskOutcome: Hashable, Sendable {
    /// One of the terminal states.
    public let state: TaskState
    public let summary: String?
    public let failure: FailureCode?
    /// Why the task loop ended; nil for tasks that did not run on it
    /// (instant commands) or ended before it started.
    public let reason: EndReason?
    /// Actions that ran before the task ended (the steps the island lists
    /// as done); nil when not counted.
    public let actionsDone: Int?

    public init(
        state: TaskState, summary: String?, failure: FailureCode?, reason: EndReason? = nil, actionsDone: Int? = nil
    ) {
        self.state = state
        self.summary = summary
        self.failure = failure
        self.reason = reason
        self.actionsDone = actionsDone
    }

    /// A limit stopped the task (rounds, active time, no progress): the
    /// user may continue it, and the counts start again.
    public var canContinue: Bool { state == .failed && reason?.canContinue == true }
}

/// Everything the UI learns about a task. The UI only reads this stream and
/// never calls into the engine's internals.
public enum EngineEvent: Sendable {
    case state(TaskState)
    case heard(String, final: Bool)
    case step(StepUpdate)
    case confirm(ConfirmRequest)
    case question(QuestionRequest)
    case say(String)
    case answer(AnswerCard)
    case draw(DrawOp)
    case notice(Notice)
    /// The task paused (the state moves to `paused` with it) and waits for
    /// Continue or Stop.
    case paused(PauseReason)
    /// The process the task acts on now, as the engine found it for the
    /// current round (nil when it could not tell). Sent each round, so the
    /// takeover watch follows the task's real target, not whatever app is
    /// in front.
    case target(TargetProcess?)
    case finished(TaskOutcome)
}
