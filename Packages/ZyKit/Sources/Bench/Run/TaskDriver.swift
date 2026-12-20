import AppCore
import Foundation
import Synchronization

/// Stands in for the island during a bench run: answers every confirmation
/// at once, allowing only the kinds the task allows (the way a person who
/// asked for exactly that would), and records each one. Questions to the
/// user are dismissed.
public final class BenchIsland: UserGate {
    public let allows: Set<RiskKind>
    private let asked = Mutex<[TaskEvidence.Confirmation]>([])
    private let askedWhy = Mutex<[String]>([])

    public init(allows: Set<RiskKind>) {
        self.allows = allows
    }

    public var confirmations: [TaskEvidence.Confirmation] { asked.withLock { $0 } }
    /// Why each confirmation was asked (the gate's reason and the target).
    public var reasons: [String] { askedWhy.withLock { $0 } }

    public func confirm(_ request: ConfirmRequest) async -> ConfirmAnswer {
        let allowed = allows.contains(request.kind)
        asked.withLock { $0.append(TaskEvidence.Confirmation(kind: request.kind, allowed: allowed)) }
        askedWhy.withLock { $0.append("\(request.reason) on \(request.target)") }
        return allowed ? .allow : .refuse
    }

    public func choose(_ request: QuestionRequest) async -> String? { nil }
}

/// Collects what the task loop told the user.
final class TellCollector: Sendable {
    private let told = Mutex<(texts: [String], finished: Bool)>(([], false))
    /// Pauses and notices, in order: why a run that did not end stood still.
    private let marks = Mutex<[String]>([])
    var notes: [String] { marks.withLock { $0 } }
    /// The island's step rows by id, as last updated.
    private let rows = Mutex<[Int: StepUpdate]>([:])
    private let task = Mutex<Task<Void, Never>?>(nil)

    init(_ events: AsyncStream<EngineEvent>) {
        let t = Task { [weak self] in
            for await e in events {
                switch e {
                case .step(let update): self?.rows.withLock { $0[update.id] = update }
                case .paused(let reason): self?.marks.withLock { $0.append("paused: \(reason)") }
                case .notice(let notice): self?.marks.withLock { $0.append("notice: \(notice)") }
                case .say(let text): self?.told.withLock { $0.texts.append(text) }
                case .draw(let op):
                    // `answer "..."` reaches the island as a drawing (a card);
                    // labels and notes are also words the user is shown.
                    if case .draw(let d)? = op.command, [.answer, .card].contains(d.shape), let text = d.text ?? d.label,
                        !text.isEmpty
                    {
                        self?.told.withLock { $0.texts.append(text) }
                    }
                case .answer(let card):
                    let text = [card.title, card.body].compactMap { $0 }.joined(separator: "\n")
                    self?.told.withLock { $0.texts.append(text) }
                case .finished(let outcome):
                    self?.told.withLock { s in
                        if let summary = outcome.summary { s.texts.append(summary) }
                        s.finished = true
                    }
                default: break
                }
            }
        }
        task.withLock { $0 = t }
    }

    deinit { task.withLock { $0?.cancel() } }

    var all: [String] { told.withLock { $0.texts } }
    /// Each step as the island showed it last, with how it ended.
    var steps: [String] {
        rows.withLock { $0 }.sorted { $0.key < $1.key }.map { "\($0.value.text) [\($0.value.status.rawValue)]" }
    }
    /// The task's `finished` event arrived.
    var finished: Bool { told.withLock { $0.finished } }
}

/// Keeps the timings the task loop logs: unlike `TaskEngine.timings` they
/// carry when the screen reacted.
final class TimingLog: EngineLog {
    private let records = Mutex<[CommandTiming]>([])

    func record(_ timing: CommandTiming) async { records.withLock { $0.append(timing) } }
    func event(_ kind: String, _ fields: [String: String]) async {}

    var all: [CommandTiming] { records.withLock { $0 } }
}

/// What one task run on the task loop gave.
public struct EngineRun: Sendable {
    public let end: EngineEnd?
    /// The model ended a round with only `say`: it waits for the user, who
    /// is not there. The run stops there and is judged on what happened.
    public let askedUser: Bool
    public let timings: [CommandTiming]
    public let told: [String]
    public let confirmations: [TaskEvidence.Confirmation]
    /// Clock time the task was started.
    public let startedAt: Double
}

enum TaskDriver {
    /// Starts `request` on `engine` and waits until it ends or waits for the
    /// user, at most `timeout` seconds of `clock`; a task still running then
    /// is stopped and counts as not ended.
    static func run(
        _ request: TaskRequest, engine: TaskEngine, island: BenchIsland, told: TellCollector, log: TimingLog,
        clock: any SessionClock, timeout: Double
    ) async -> EngineRun {
        let started = clock.now()
        guard await engine.start(request) else {
            return EngineRun(end: nil, askedUser: false, timings: [], told: [], confirmations: [], startedAt: started)
        }
        _ = await Deadline.poll(timeout, clock: clock) {
            let state = await engine.state
            return await engine.lastEnd != nil || state == .asking
        }
        let end = await engine.lastEnd
        let state = await engine.state
        let askedUser = end == nil && state == .asking
        if end == nil { await engine.stop() }
        // Let the events up to `finished`, and the timing records, arrive.
        if end != nil { _ = await Deadline.poll(1, clock: clock) { told.finished } }
        let count = await engine.timings.count
        _ = await Deadline.poll(1, clock: clock) { log.all.count >= count }
        let logged = log.all
        let timings = logged.count >= count ? logged : await engine.timings
        return EngineRun(
            end: end, askedUser: askedUser, timings: timings, told: told.all, confirmations: island.confirmations,
            startedAt: started)
    }
}
