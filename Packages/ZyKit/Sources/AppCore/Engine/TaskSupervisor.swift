import Foundation

/// What the takeover watch needs to know about the running task.
public struct TaskWatchState: Equatable, Sendable {
    public var state: TaskState
    public var mode: RunMode
    /// The process the task acts on, as the engine found it (`.target`
    /// events); nil until it is known. Never the app that happens to be in
    /// front: in background mode the user works in other apps meanwhile.
    public var target: pid_t?

    public init(state: TaskState = .idle, mode: RunMode = .background, target: pid_t? = nil) {
        self.state = state
        self.mode = mode
        self.target = target
    }
}

/// The Mac-side guards that run next to a task: the input watch (Esc
/// twice, the user taking over), the hold watchdog and the secure-input
/// watch; and reading aloud, which the user may stop at any time.
@MainActor
public protocol TaskGuards: AnyObject {
    /// A task begins or continues: Esc twice may stop it again and the
    /// watches run.
    func arm(mode: RunMode)
    /// The task's state, mode or target changed.
    func update(_ watch: TaskWatchState)
    /// The task ended: the watches stop.
    func disarm()
    /// With no task: keeps only the input watch's Esc running (on) or
    /// stops it (off), so Esc stops reading aloud after a task ended. Only
    /// where the system lets the app watch keys; never takes over.
    func listen(_ on: Bool)
    /// Stops reading aloud at once.
    func stopReading()
}

/// Passes a task's events on and keeps the guards in step with it, the
/// same way for a new task and for one continued after a limit stopped it:
/// the guards are armed before the task begins, follow its state and its
/// real target, and are disarmed when it ends. A task that a newer one
/// replaced no longer touches the guards.
///
/// Stopping and Esc also stop reading aloud, whether or not a task runs:
/// the summary of a finished task is read after the task ended, so while
/// something is read with no task running, the input watch keeps running
/// for Esc alone (`readingChanged`).
@MainActor
public final class TaskSupervisor {
    /// One task's claim on the guards, from `begin`.
    public struct Ticket: Hashable, Sendable {
        let id: UInt64
        /// The task that held the guards before (still running or not).
        let prior: UInt64?
    }

    /// Weak: the guards' owner usually holds this supervisor.
    private weak var guards: (any TaskGuards)?
    private var last: UInt64 = 0
    /// The task that holds the guards.
    private var active: UInt64?
    /// Tasks whose events are being followed.
    private var following: Set<UInt64> = []
    private var watches: [UInt64: TaskWatchState] = [:]
    /// Something is being read aloud, or waits to be.
    private var reading = false

    public init(guards: any TaskGuards) {
        self.guards = guards
    }

    /// The guards are armed for a task.
    public var isGuarding: Bool { active != nil }

    /// A task (new or continued) is about to begin in `mode`: the guards
    /// are armed now, before its first action. Pass the ticket to `follow`
    /// with the task's events, or to `abandon` when nothing began.
    public func begin(mode: RunMode) -> Ticket {
        last &+= 1
        let ticket = Ticket(id: last, prior: active)
        active = ticket.id
        watches[ticket.id] = TaskWatchState(state: .starting, mode: mode)
        guards?.arm(mode: mode)
        guards?.update(watches[ticket.id]!)
        return ticket
    }

    /// Nothing began for `ticket` (the words went to the running task, the
    /// model cannot be used, there was nothing to continue): the task that
    /// held the guards before gets them back if it still runs; otherwise
    /// they are disarmed.
    public func abandon(_ ticket: Ticket) {
        watches[ticket.id] = nil
        guard active == ticket.id else { return }
        if let prior = ticket.prior, following.contains(prior), let w = watches[prior] {
            active = prior
            guards?.update(w)
        } else {
            active = nil
            guards?.disarm()
            if reading { guards?.listen(true) }
        }
    }

    /// Reads the task's events to their end, passing each to `deliver` and
    /// keeping the guards in step. When the task ends (or its stream ends
    /// first), the guards are disarmed unless a newer task holds them.
    public func follow(
        _ ticket: Ticket, _ events: AsyncStream<EngineEvent>, deliver: (EngineEvent) -> Void
    ) async {
        following.insert(ticket.id)
        defer {
            following.remove(ticket.id)
            end(ticket)
        }
        for await event in events {
            deliver(event)
            // Kept current even while another ticket holds the guards, so
            // the guards get the right state back on `abandon`.
            guard var w = watches[ticket.id] else { continue }
            switch event {
            case .state(let s):
                w.state = s
            case .target(let t):
                w.target = t?.pid
            case .finished:
                end(ticket)
                continue
            default:
                continue
            }
            guard w != watches[ticket.id] else { continue }
            watches[ticket.id] = w
            if active == ticket.id { guards?.update(w) }
        }
    }

    /// The stop button, the stop shortcut or the stop relay: reading aloud
    /// stops too, with or without a task.
    public func userStopped() {
        guards?.stopReading()
    }

    /// Esc on the island: reading aloud stops (as every Esc does).
    public func escapePressed() {
        guards?.stopReading()
    }

    /// Reading aloud started (`busy`) or ended. With no task running, the
    /// Esc watch runs exactly while something is read; while a task runs
    /// its own watch hears Esc.
    public func readingChanged(_ busy: Bool) {
        guard busy != reading else { return }
        reading = busy
        if active == nil { guards?.listen(busy) }
    }

    private func end(_ ticket: Ticket) {
        watches[ticket.id] = nil
        guard active == ticket.id else { return }
        active = nil
        guards?.disarm()
        if reading { guards?.listen(true) }
    }
}
