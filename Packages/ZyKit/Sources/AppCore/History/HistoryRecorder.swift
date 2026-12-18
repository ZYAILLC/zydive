import Foundation

/// What the interface knows about a task when its first event arrives.
public struct HistoryTaskInfo: Hashable, Sendable {
    /// The request in the user's own words.
    public var request: String
    public var mode: RunMode
    public var origin: RequestOrigin
    /// The model's name as the interface shows it.
    public var model: String?

    public init(request: String, mode: RunMode, origin: RequestOrigin = .user, model: String? = nil) {
        self.request = request
        self.mode = mode
        self.origin = origin
        self.model = model
    }
}

/// One task's record while it runs, built from its engine events.
///
/// Only the parts History keeps are taken from the events: step titles are
/// chosen by code from the step's command (`StepPhrase`), so typed text,
/// keys typed one by one and a model's sentences never reach the record;
/// a confirmation keeps its kind, target name and app and the answer, never
/// its preview or a model's note; what was heard, said or drawn is dropped.
public struct HistoryDraft: Sendable {
    public let info: HistoryTaskInfo
    public let startedAt: Date

    private var order: [Int] = []
    private var latest: [Int: StepUpdate] = [:]
    private var stepApps: [Int: String] = [:]
    /// Steps that typed into a password field (their confirmation said so).
    private var secureSteps: Set<Int> = []
    private var confirmations: [PendingConfirmation] = []
    private var lastStep: Int?
    private var currentApp: String?
    private var apps: [String] = []
    private var answer: String?

    struct PendingConfirmation: Sendable {
        var stepID: Int?
        var kind: RiskKind
        var password: Bool
        var target: String
        var app: String?
        var answer: HistoryConfirmation.Answer?
    }

    public init(_ info: HistoryTaskInfo, startedAt: Date) {
        self.info = info
        self.startedAt = startedAt
    }

    /// Takes what History keeps from `event`. `appName` turns a bundle id
    /// into the app's name.
    public mutating func apply(_ event: EngineEvent, appName: (String) -> String?) {
        switch event {
        case .target(let target):
            currentApp = target?.bundleID.flatMap(appName).map { HistoryRedaction.clean($0, limit: 60) }
            if let app = currentApp { note(app) }
        case .step(let update):
            if latest[update.id] == nil {
                order.append(update.id)
                stepApps[update.id] = currentApp
            }
            latest[update.id] = update
            if update.status == .active || update.status == .confirming { lastStep = update.id }
            if let i = confirmations.lastIndex(where: { $0.stepID == update.id && $0.answer == nil }),
                update.status == .done
            {
                confirmations[i].answer = .allowed
            }
        case .confirm(let request):
            let app = request.appName.map { HistoryRedaction.clean($0, limit: 60) }
            if let app { note(app) }
            let password = request.reason == .secureField
            if password, let step = lastStep { secureSteps.insert(step) }
            confirmations.append(
                PendingConfirmation(
                    stepID: lastStep, kind: request.kind, password: password,
                    target: HistoryRedaction.clean(request.target, limit: StepPhrase.maxName), app: app ?? currentApp))
        case .paused(.confirmUnanswered):
            if let i = confirmations.lastIndex(where: { $0.answer == nil }) { confirmations[i].answer = .unanswered }
        case .answer(let card):
            answer = card.body
        case .state, .heard, .question, .say, .draw, .notice, .paused, .finished:
            break
        }
    }

    private mutating func note(_ app: String) {
        guard !app.isEmpty, !apps.contains(app) else { return }
        apps.append(app)
    }

    /// The record for a task that ended with `outcome` at `end`; nil when
    /// nothing happened that is worth keeping (the task could not start:
    /// no model set up, nothing to continue).
    public func finish(_ outcome: TaskOutcome, at end: Date) -> HistoryRecord? {
        let rawSummary = outcome.summary ?? answer
        if order.isEmpty, confirmations.isEmpty, rawSummary == nil, outcome.state == .failed, outcome.failure == nil {
            return nil
        }
        let request = HistoryRedaction.redact(info.request)
        let summary = rawSummary.map { HistoryRedaction.redact($0, limit: HistoryRedaction.summaryLimit).text }
        let result = HistoryResult(outcome, summary: summary.flatMap { $0.isEmpty ? nil : $0 })
        var pending = confirmations
        for i in pending.indices where pending[i].answer == nil {
            pending[i].answer = outcome.failure == .refused && i == pending.count - 1 ? .declined : .unanswered
        }
        return HistoryRecord(
            request: request.text, redacted: request.redacted, origin: HistoryOrigin(info.origin), startedAt: startedAt,
            duration: max(0, end.timeIntervalSince(startedAt)), mode: info.mode,
            model: info.model.map { HistoryRedaction.clean($0, limit: 80) }, apps: apps,
            timeline: timeline(pending), result: result)
    }

    /// Step rows in order, each after the confirmations asked for it.
    /// Consecutive steps with the same title merge into one row, as in the
    /// island; a step with a confirmation, and a failed or skipped step,
    /// stay their own row.
    private func timeline(_ pending: [PendingConfirmation]) -> [HistoryEntry] {
        struct Row {
            var firstID: Int
            var title: LocalizedText
            var status: StepUpdate.Status
            var durationMs: Int?
            var count: Int
            var app: String?
            var secure: Bool
        }
        var rows: [Row] = []
        var confirmedRows: [Int: [PendingConfirmation]] = [:]
        let asked = Dictionary(grouping: pending.filter { $0.stepID != nil }) { $0.stepID! }
        for id in order {
            guard let u = latest[id] else { continue }
            let secure = secureSteps.contains(id)
            let title = secure ? StepPhrase.text(.type, secure: true) : StepPhrase.text(forStepLine: u.text)
            var status = u.status
            if status == .active { status = .skipped }
            let app = stepApps[id]
            if asked[id] == nil, let last = rows.last, last.title == title, last.secure == secure,
                StepList.mergeable(last.status, status), confirmedRows[last.firstID] == nil
            {
                let total: Int? =
                    switch (last.durationMs, u.durationMs) {
                    case (nil, nil): nil
                    case (let a, let b): (a ?? 0) + (b ?? 0)
                    }
                rows[rows.count - 1] = Row(
                    firstID: last.firstID, title: title, status: status, durationMs: total, count: last.count + 1,
                    app: last.app ?? app, secure: secure)
            } else {
                rows.append(
                    Row(firstID: id, title: title, status: status, durationMs: u.durationMs, count: 1, app: app, secure: secure))
            }
            if let a = asked[id] { confirmedRows[id] = a }
        }
        var out: [HistoryEntry] = pending.filter { $0.stepID == nil || latest[$0.stepID!] == nil }.map(Self.entry)
        for row in rows {
            out += (confirmedRows[row.firstID] ?? []).map(Self.entry)
            out.append(
                .step(
                    HistoryStep(
                        title: HistoryText(row.title), status: row.status, durationMs: row.durationMs, count: row.count,
                        app: row.app, secure: row.secure)))
        }
        return out
    }

    private static func entry(_ c: PendingConfirmation) -> HistoryEntry {
        .confirmation(
            HistoryConfirmation(
                kind: c.kind, password: c.password, target: c.target, app: c.app, answer: c.answer ?? .unanswered))
    }
}

/// Turns the engine events of each task into a History record when the
/// task ends, and adds it to the store. Nothing is collected while History
/// is off.
@MainActor
public final class HistoryRecorder {
    private let store: HistoryStore
    private let now: () -> Date
    private let appName: (String) -> String?
    private var draft: HistoryDraft?

    /// `appName` turns a bundle id into the app's name (the app asks the
    /// system; nil when unknown).
    public init(store: HistoryStore, now: @escaping () -> Date = Date.init, appName: @escaping (String) -> String?) {
        self.store = store
        self.now = now
        self.appName = appName
    }

    /// A task is being recorded now.
    public var isRecording: Bool { draft != nil }

    /// Hears every engine event. The first event of a task begins its
    /// record with `begin()` (nil: the task is not recorded); `.finished`
    /// ends it.
    public func handle(_ event: EngineEvent, begin: () -> HistoryTaskInfo?) {
        if draft == nil {
            guard store.isRecording, let info = begin(), !info.request.isEmpty else { return }
            draft = HistoryDraft(info, startedAt: now())
        }
        guard var d = draft else { return }
        if case .finished(let outcome) = event {
            draft = nil
            guard store.isRecording, let record = d.finish(outcome, at: now()) else { return }
            store.add(record)
            return
        }
        d.apply(event, appName: appName)
        draft = d
    }
}
