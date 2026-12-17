import Foundation

/// A confirmation shown in the island before a risky action.
///
/// The title is chosen by the UI from `reason` only. `detail` is built by the
/// safety policy from trusted data (element role, app name); for secure fields
/// it never contains the text to be typed.
public struct ConfirmRequest: Identifiable, Sendable {
    public let id: UUID
    public let reason: AskReason
    /// Localized name of the target app, from the system.
    public let appName: String?
    public let detail: String?
    /// Seconds to wait for an answer before treating it as no answer (15, 30 or 60).
    public let timeout: Double

    public init(id: UUID = UUID(), reason: AskReason, appName: String?, detail: String?, timeout: Double) {
        self.id = id
        self.reason = reason
        self.appName = appName
        self.detail = detail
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
