import Foundation

/// Interface text by key: the UI looks `key` up in its string tables (English
/// and Simplified Chinese) and fills in `args` in order. Keys and their
/// placeholders are chosen by code; `args` carry trusted names only (an
/// element's name as the system reports it, an app name, a web site's host).
public struct LocalizedText: Hashable, Sendable {
    public let key: String
    public let args: [String]

    public init(_ key: String, _ args: [String] = []) {
        self.key = key
        self.args = args
    }
}

/// A confirmation shown in the island before a risky action.
///
/// The title is built by the safety policy from `kind` and the target's
/// name, never from a sentence a model wrote (screen content may try to
/// steer the model). A model's explanation may only appear as `aiNote`,
/// shown as secondary text marked as coming from the AI. For a password
/// field `preview` is always nil.
public struct ConfirmRequest: Identifiable, Sendable {
    public let id: UUID
    public let kind: RiskKind
    public let reason: AskReason
    /// "Send “Reply” in Mail?"
    public let title: LocalizedText
    /// "It cannot be taken back once sent."
    public let consequence: LocalizedText
    /// The button that performs the action ("Send"); never the default.
    public let allowLabel: LocalizedText
    /// The button that declines ("Don't Send"); the default focus.
    public let refuseLabel: LocalizedText
    /// What the action lands on: the element's name, a web site's host, or
    /// "" when nothing is known (the title then names the app only).
    public let target: String
    /// Localized name of the target app, from the system.
    public let appName: String?
    /// Text that will be typed or sent, at most 200 characters; nil for
    /// password fields and for actions that type nothing.
    public let preview: String?
    /// A model's own explanation, shown as secondary text marked as AI
    /// written. Never used by the safety checks.
    public let aiNote: String?
    /// `SessionClock` seconds after which no answer counts as `.timeout`.
    public let deadline: Double
    /// Seconds to wait for an answer (15, 30 or 60).
    public let timeout: Double
    /// Which check asked, as the gate names it ("judge:timeout",
    /// "return_may_send"): for diagnosis, never shown, never screen text.
    public let source: String

    public init(
        id: UUID = UUID(), kind: RiskKind, reason: AskReason, title: LocalizedText, consequence: LocalizedText,
        allowLabel: LocalizedText, refuseLabel: LocalizedText, target: String, appName: String?, preview: String?,
        aiNote: String? = nil, deadline: Double, timeout: Double, source: String = ""
    ) {
        self.source = source
        self.id = id
        self.kind = kind
        self.reason = reason
        self.title = title
        self.consequence = consequence
        self.allowLabel = allowLabel
        self.refuseLabel = refuseLabel
        self.target = target
        self.appName = appName
        self.preview = preview
        self.aiNote = aiNote
        self.deadline = deadline
        self.timeout = timeout
    }
}

public enum ConfirmAnswer: Hashable, Sendable {
    case allow
    case refuse
    /// No answer in time: the action is not performed and the task pauses.
    case timeout
}

/// A question the model asked with `ask`, with up to four options.
public struct QuestionRequest: Identifiable, Sendable {
    public let id: UUID
    public let question: String
    public let options: [String]

    public init(id: UUID = UUID(), question: String, options: [String]) {
        self.id = id
        self.question = question
        self.options = Array(options.prefix(4))
    }
}

/// The user's side of confirmations and questions. Only real user input
/// may answer: events the app posts itself and external tools can never
/// confirm (implementations must enforce this).
public protocol UserGate: Sendable {
    func confirm(_ request: ConfirmRequest) async -> ConfirmAnswer
    /// The chosen or typed answer, or nil when dismissed.
    func choose(_ request: QuestionRequest) async -> String?
}
