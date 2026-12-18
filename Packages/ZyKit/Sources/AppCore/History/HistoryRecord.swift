import Foundation

/// One finished task in History.
///
/// What is kept: the request in the user's words (with anything that looks
/// like a password, code or key hidden, `HistoryRedaction`), when it ran and
/// for how long, the mode, the model, the step titles (chosen by code from
/// what each action did, `StepPhrase`), the user's answers to confirmations
/// and the result. Never kept: screenshots, recordings, typed text, the
/// text a confirmation previewed, a model's notes, or anything typed into a
/// password field (such a step is marked as a password step, without text).
public struct HistoryRecord: Hashable, Sendable, Codable, Identifiable {
    public let id: UUID
    /// The request as the user said or typed it, after `HistoryRedaction`.
    public let request: String
    /// Part of the request was hidden: it cannot be run again as it is.
    public let redacted: Bool
    public let origin: HistoryOrigin
    public let startedAt: Date
    /// Seconds from the start to the end of the task.
    public let duration: Double
    public let mode: RunMode
    /// The model's name as the interface showed it; nil for instant
    /// commands that needed none, or when none was set up.
    public let model: String?
    /// Names of the apps the task acted on, in the order it reached them.
    public let apps: [String]
    public let timeline: [HistoryEntry]
    public let result: HistoryResult

    public init(
        id: UUID = UUID(), request: String, redacted: Bool, origin: HistoryOrigin, startedAt: Date, duration: Double,
        mode: RunMode, model: String?, apps: [String], timeline: [HistoryEntry], result: HistoryResult
    ) {
        self.id = id
        self.request = request
        self.redacted = redacted
        self.origin = origin
        self.startedAt = startedAt
        self.duration = duration
        self.mode = mode
        self.model = model
        self.apps = apps
        self.timeline = timeline
        self.result = result
    }

    /// The step rows of the timeline, without the confirmations.
    public var steps: [HistoryStep] {
        timeline.compactMap { if case .step(let s) = $0 { s } else { nil } }
    }
}

/// Who asked for the task (`RequestOrigin`, as stored).
public enum HistoryOrigin: Hashable, Sendable, Codable {
    case user
    case routine
    /// Another AI tool, by the name it gave itself (display only).
    case externalTool(name: String)
    case agy
    case liveModel

    public init(_ origin: RequestOrigin) {
        switch origin {
        case .user: self = .user
        case .routine: self = .routine
        case .externalTool(let name): self = .externalTool(name: HistoryRedaction.clean(name, limit: 40))
        case .agy: self = .agy
        case .liveModel: self = .liveModel
        }
    }

    /// The origin a task started from this record has: the user for the
    /// user's own requests and routines, the same origin otherwise.
    public var requestOrigin: RequestOrigin {
        switch self {
        case .user, .routine: .user
        case .externalTool(let name): .externalTool(name: name)
        case .agy: .agy
        case .liveModel: .liveModel
        }
    }

    /// Not the user's own request: another AI tool, Antigravity or the
    /// realtime model asked for it.
    public var isExternal: Bool {
        switch self {
        case .user, .routine: false
        case .externalTool, .agy, .liveModel: true
        }
    }
}

/// Interface text by key, as stored (`LocalizedText`).
public struct HistoryText: Hashable, Sendable, Codable {
    public let key: String
    public let args: [String]

    public init(_ key: String, _ args: [String] = []) {
        self.key = key
        self.args = args
    }

    public init(_ text: LocalizedText) {
        self.init(text.key, text.args)
    }

    public var localized: LocalizedText { LocalizedText(key, args) }
}

/// One row of the timeline: a step or a confirmation the user answered.
public enum HistoryEntry: Hashable, Sendable, Codable {
    case step(HistoryStep)
    case confirmation(HistoryConfirmation)
}

/// One step row, as the island listed it (`StepRow`).
public struct HistoryStep: Hashable, Sendable, Codable {
    /// The step title chosen by code (`StepPhrase`); never a model's sentence
    /// and never typed text.
    public let title: HistoryText
    public let status: StepUpdate.Status
    /// Total time of the step's actions that finished, in milliseconds.
    public let durationMs: Int?
    /// How many actions this row stands for (three scrolls in a row are one).
    public let count: Int
    /// The app it acted on, when known.
    public let app: String?
    /// Text was typed into a password field here. The text itself is never kept.
    public let secure: Bool

    public init(
        title: HistoryText, status: StepUpdate.Status, durationMs: Int?, count: Int = 1, app: String? = nil,
        secure: Bool = false
    ) {
        self.title = title
        self.status = status
        self.durationMs = durationMs
        self.count = count
        self.app = app
        self.secure = secure
    }
}

/// A confirmation and the user's answer. The previewed text and any model
/// note are never kept.
public struct HistoryConfirmation: Hashable, Sendable, Codable {
    public enum Answer: String, Hashable, Sendable, Codable {
        case allowed, declined
        /// No answer in time, or the task ended before one: the step did not run.
        case unanswered
    }

    public let kind: RiskKind
    /// The confirmation was for typing into a password field.
    public let password: Bool
    /// What the action landed on: the element's name or a web site's host
    /// (as the confirmation showed it); "" when unknown.
    public let target: String
    public let app: String?
    public let answer: Answer

    public init(kind: RiskKind, password: Bool, target: String, app: String?, answer: Answer) {
        self.kind = kind
        self.password = password
        self.target = target
        self.app = app
        self.answer = answer
    }
}

/// How the task ended.
public struct HistoryResult: Hashable, Sendable, Codable {
    public enum Status: String, Hashable, Sendable, Codable {
        case done
        /// The model said it finished but the check could not confirm it.
        case unverified
        case failed
        /// The user stopped it.
        case stopped
        /// The user declined a confirmation, which ended the task.
        case declined
    }

    public let status: Status
    public let failure: FailureCode?
    /// The task's own summary or answer, after `HistoryRedaction`, at most
    /// `HistoryRedaction.summaryLimit` characters.
    public let summary: String?

    public init(status: Status, failure: FailureCode?, summary: String?) {
        self.status = status
        self.failure = failure
        self.summary = summary
    }

    public init(_ outcome: TaskOutcome, summary: String?) {
        let status: Status
        switch outcome.state {
        case .done: status = .done
        case .unverified: status = .unverified
        case .stopped: status = outcome.failure == .refused ? .declined : .stopped
        default: status = outcome.failure == .refused ? .declined : .failed
        }
        self.init(status: status, failure: outcome.failure, summary: summary)
    }
}

/// What "Run again" starts: the stored request as the user's own task, in
/// the stored mode (or a dry run when that mode is not offered now). No
/// step and no coordinate is replayed; the task is planned anew and goes
/// through the same safety checks and confirmations as any other request.
public struct HistoryRerun: Hashable, Sendable {
    public let text: String
    public let mode: RunMode
    /// `.user` for the user's own requests and routines. A task another AI
    /// tool (or Antigravity, or the realtime model) asked for keeps its
    /// origin: its text is still not the user's words, so it never spares a
    /// new web site the question, and every action of it asks first.
    public let origin: RequestOrigin

    /// nil when the record cannot be run again: part of the request was
    /// hidden, or nothing is left of it.
    public init?(_ record: HistoryRecord) {
        let text = record.request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !record.redacted, !text.isEmpty else { return nil }
        self.text = text
        mode = record.mode.offeredOrDryRun
        origin = record.origin.requestOrigin
    }
}
