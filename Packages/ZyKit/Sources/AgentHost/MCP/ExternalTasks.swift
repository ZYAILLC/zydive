import AppCore
import Foundation

/// How the app starts a task another AI tool asked for (`zydive_run_task`).
public protocol ExternalTaskStarter: Sendable {
    /// Starts `text` in `mode` as a task from `origin`, on the app's own
    /// task loop, shown in the island like any task. The text is never the
    /// user's words (see `RequestOrigin.speaksForUser`): every action of it
    /// asks the user first.
    func startTask(_ text: String, mode: RunMode, origin: RequestOrigin) async -> ExternalTaskLaunch
    /// Stops the task running now (as the island's Stop does).
    func stopTask() async
}

/// Whether the app took a task.
public enum ExternalTaskLaunch: Sendable {
    /// It runs; its events, ending with `finished`.
    case started(AsyncStream<EngineEvent>)
    /// The user's own task (or another one) runs: nothing started.
    case busy
    /// No task model is set up, or it cannot be used for tasks from other
    /// tools (Antigravity); nothing started.
    case unavailable
}

/// The tasks other AI tools started, for `zydive_task_status` and
/// `zydive_stop`.
///
/// - One at a time, and only while nothing else runs: a tool's task never
///   joins or stops the user's.
/// - The mode is the user's current default; a tool may only ask for a dry
///   run on top (`dry_run`), never for another mode.
/// - A tool sees and stops only the tasks it started (by its access token).
/// - Finished tasks are kept for `keep` of them, newest last.
public actor ExternalTasks {
    public enum Phase: String, Sendable, Hashable {
        case starting, working
        /// Waiting for the user (a confirmation or a question in the island).
        case waitingForUser = "waiting_for_user"
        case paused
        case done
        /// The model said it finished; the check could not confirm it.
        case unverified
        case failed, stopped

        public var isFinal: Bool {
            switch self {
            case .done, .unverified, .failed, .stopped: true
            default: false
            }
        }
    }

    public struct Status: Sendable, Hashable {
        public let id: UUID
        public var phase: Phase
        public let mode: RunMode
        /// Actions that ran so far.
        public var actionsDone: Int
        /// The model's closing words; not checked unless `phase` is `done`.
        public var summary: String?
        /// Why it failed or stopped, as a failure code.
        public var failure: String?
    }

    public enum StartRefusal: Error, Sendable, Hashable {
        case busy
        case unavailable
        case stopped
    }

    private struct Record {
        var status: Status
        let owner: String
        var pump: Task<Void, Never>?
    }

    private let starter: any ExternalTaskStarter
    private let mode: @Sendable () async -> RunMode
    private let isStopped: @Sendable () -> Bool
    private let keep: Int
    private var records: [UUID: Record] = [:]
    private var order: [UUID] = []
    private var running: UUID?

    /// - Parameters:
    ///   - mode: the user's default mode now.
    ///   - isStopped: the stop switch is tripped (nothing starts until the
    ///     user starts the app again).
    public init(
        starter: any ExternalTaskStarter, mode: @escaping @Sendable () async -> RunMode,
        isStopped: @escaping @Sendable () -> Bool = { false }, keep: Int = 20
    ) {
        self.starter = starter
        self.mode = mode
        self.isStopped = isStopped
        self.keep = max(1, keep)
    }

    /// Starts `task` for `client`. The mode is the user's; `dryRun` can
    /// only make it a dry run.
    public func start(_ task: String, dryRun: Bool, client: MCPClient) async throws(StartRefusal) -> Status {
        if isStopped() { throw .stopped }
        if running != nil { throw .busy }
        let chosen = dryRun ? RunMode.dryRun : await mode()
        let id = UUID()
        // Taken before the first suspension below: a second call is busy.
        running = id
        let launch = await starter.startTask(task, mode: chosen, origin: client.origin)
        switch launch {
        case .busy:
            running = nil
            throw .busy
        case .unavailable:
            running = nil
            throw .unavailable
        case .started(let events):
            let status = Status(id: id, phase: .starting, mode: chosen, actionsDone: 0, summary: nil, failure: nil)
            records[id] = Record(status: status, owner: client.tokenID, pump: nil)
            order.append(id)
            records[id]?.pump = Task { [weak self] in
                for await e in events { await self?.apply(e, to: id) }
                await self?.ended(id)
            }
            trim()
            return status
        }
    }

    /// The task's status; nil when `client` did not start it or it is gone.
    public func status(_ id: UUID, client: MCPClient) -> Status? {
        guard let r = records[id], r.owner == client.tokenID else { return nil }
        return r.status
    }

    /// Stops the task if it still runs; nil when `client` did not start it.
    public func stop(_ id: UUID, client: MCPClient) async -> Status? {
        guard let r = records[id], r.owner == client.tokenID else { return nil }
        if running == id, !r.status.phase.isFinal { await starter.stopTask() }
        return records[id]?.status
    }

    /// The task running now, if any.
    public var current: UUID? { running }

    private func apply(_ event: EngineEvent, to id: UUID) {
        guard var r = records[id] else { return }
        switch event {
        case .state(let s):
            if !r.status.phase.isFinal { r.status.phase = Self.phase(s) ?? r.status.phase }
        case .confirm, .question:
            if !r.status.phase.isFinal { r.status.phase = .waitingForUser }
        case .paused:
            if !r.status.phase.isFinal { r.status.phase = .paused }
        case .step(let step):
            if step.status == .done { r.status.actionsDone += 1 }
        case .finished(let outcome):
            r.status.phase = Self.phase(outcome.state) ?? .failed
            r.status.summary = outcome.summary
            r.status.failure = outcome.failure?.rawValue
            if let n = outcome.actionsDone { r.status.actionsDone = n }
        default:
            break
        }
        records[id] = r
    }

    private func ended(_ id: UUID) {
        if var r = records[id], !r.status.phase.isFinal {
            r.status.phase = .stopped
            records[id] = r
        }
        records[id]?.pump = nil
        if running == id { running = nil }
    }

    private func trim() {
        while order.count > keep, let first = order.first, first != running {
            order.removeFirst()
            records[first] = nil
        }
    }

    static func phase(_ s: TaskState) -> Phase? {
        switch s {
        case .idle, .listening: nil
        case .starting: .starting
        case .working: .working
        case .confirming, .asking: .waitingForUser
        case .paused: .paused
        case .done: .done
        case .unverified: .unverified
        case .failed: .failed
        case .stopped: .stopped
        }
    }
}
