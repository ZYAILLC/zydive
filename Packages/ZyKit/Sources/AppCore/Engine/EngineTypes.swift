import Foundation

/// A task the user asked for.
public struct TaskRequest: Sendable {
    /// The request in the user's own words.
    public var text: String
    public var mode: RunMode
    public var origin: RequestOrigin
    /// BCP 47 code of the language the user spoke or typed.
    public var language: String
    public var preferences: UserPreferences
    /// Every app's notes; each turn sends only those of the app in front
    /// (`preferences(forFront:)`).
    public var appNotes: AppNotesBook

    public init(
        _ text: String, mode: RunMode, origin: RequestOrigin = .user, language: String = "en",
        preferences: UserPreferences = .none, appNotes: AppNotesBook = .empty
    ) {
        self.text = text
        self.mode = mode
        self.origin = origin
        self.language = language
        self.preferences = preferences
        self.appNotes = appNotes
    }
}

/// Why a task ended. The UI looks up its text by this value; `canContinue`
/// says whether "Continue" is offered.
public enum EndReason: String, Hashable, Sendable, Codable {
    /// Finished and the completion check agreed (or nothing had to be checked).
    case done
    /// The model said it finished but the check could not confirm it.
    case unverified
    /// A dry run listed its steps.
    case planned
    /// Guide mode answered.
    case answered
    case roundLimit = "round_limit"
    case timeLimit = "time_limit"
    case noProgress = "no_progress"
    /// The same actions a third time with nothing changing on screen.
    case repeating
    /// Actions failed several times in a row.
    case failures
    /// A hard safety rule refused actions twice.
    case hardDenied = "hard_denied"
    /// The user declined a confirmation.
    case declined
    /// The model's usage limit is reached.
    case quota
    /// The model kept failing, or cannot be used as set up.
    case modelFailed = "model_failed"
    /// No screen frame arrived.
    case noFrames = "no_frames"
    /// The user dismissed the model's question.
    case questionDismissed = "question_dismissed"
    /// The user stopped the task.
    case stopped

    /// Limits that the user may lift by continuing; the counts start again.
    public var canContinue: Bool {
        switch self {
        case .roundLimit, .timeLimit, .noProgress: true
        default: false
        }
    }
}

/// How the last task ended, with what the island shows next to it.
public struct EngineEnd: Hashable, Sendable {
    public let outcome: TaskOutcome
    public let reason: EndReason
    public let rounds: Int
    /// Plan steps marked finished.
    public let stepsDone: Int
    /// Actions that ran.
    public let actions: Int
}

/// One line of a dry run, as listed to the user.
public struct PlannedStep: Hashable, Sendable {
    /// The line as the model wrote it (typed text left out).
    public let text: String
    /// The line would ask the user first.
    public let asksFirst: Bool
    /// A safety rule would refuse it.
    public let refused: Bool
}

/// Text for the island's step list: the line as written, without the text a
/// line would type (it may be a secret). Keys that type characters are text
/// too: `press h+u+n+t+e+r` into a password field is a password, so a press,
/// hold or release of character keys shows without its keys, whatever field
/// has the focus. Shortcuts (`press cmd+c`) and keys that type nothing
/// (`press return`) show as written.
enum StepText {
    static func of(_ line: ParsedLine) -> String {
        switch line.command {
        case .type: return "type"
        case .typeElement(let e, _): return "type #\(e.number)"
        case .press(let keys) where showsTypedKeys(keys): return "type"
        case .hold(let key) where showsTypedKeys([key]): return "hold"
        case .release(let key) where showsTypedKeys([key]): return "release"
        default: return line.asWritten
        }
    }

    /// The line as models see it later (the planner's "Commands run", the
    /// judges' recent actions): as written, except that a line typing into
    /// a password field, or into anything else the user was asked about as
    /// a credential, leaves out what it typed, like the step list does.
    static func remembered(_ report: RunReport) -> String {
        let line = report.line
        guard report.kind == .credential else { return line.canonical }
        switch line.command {
        case .type, .typeElement: return of(line)
        case .press(let keys) where showsTypedKeys(keys): return of(line)
        case .hold(let key) where showsTypedKeys([key]): return of(line)
        case .release(let key) where showsTypedKeys([key]): return of(line)
        default: return line.canonical
        }
    }

    /// Whether listing these keys would show characters they type: any
    /// character key, unless the keys are a shortcut (Command or Control
    /// with exactly one other key, like `cmd+c` or `cmd+v`, which type no
    /// character of their own).
    static func showsTypedKeys(_ keys: [String]) -> Bool {
        let lower = keys.map { $0.lowercased() }
        let rest = lower.filter { !Keys.isModifier($0) }
        guard rest.contains(where: SafetyGate.producesCharacter) else { return false }
        let shortcut = lower.contains(where: SafetyGate.chordModifiers.contains) && rest.count == 1
        return !shortcut
    }
}
