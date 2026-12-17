import Foundation

/// The task states and the moves between them:
///
/// ```
/// idle → listening → starting → working ⇄ confirming
///                                  ⇅ ⇅
///                              asking paused (user took over)
///                                  │
///             done / unverified / failed / stopped
/// ```
///
/// Any state may stop. A failed task (a limit reached) may start again when
/// the user continues it.
public struct TaskStateMachine: Sendable {
    public private(set) var state: TaskState = .idle

    public init() {}

    /// The states each state may move to.
    public static let moves: [TaskState: Set<TaskState>] = [
        .idle: [.listening, .starting],
        .listening: [.idle, .starting],
        .starting: [.working, .confirming, .asking, .paused, .done, .unverified, .failed],
        .working: [.confirming, .asking, .paused, .done, .unverified, .failed],
        .confirming: [.working, .paused, .failed],
        .asking: [.working, .paused, .failed],
        .paused: [.working, .failed],
        .done: [.idle, .listening, .starting],
        .unverified: [.idle, .listening, .starting],
        .failed: [.idle, .listening, .starting],
        .stopped: [.idle, .listening, .starting],
    ]

    /// States with a task under way: each of them may stop.
    public static let active: Set<TaskState> = [.starting, .working, .confirming, .asking, .paused]

    public static func allows(_ from: TaskState, _ to: TaskState) -> Bool {
        if to == .stopped { return active.contains(from) }
        return moves[from]?.contains(to) == true
    }

    /// Moves to `next` when allowed. Returns whether it moved.
    @discardableResult
    public mutating func move(to next: TaskState) -> Bool {
        guard Self.allows(state, next) else { return false }
        state = next
        return true
    }
}
