import Foundation

/// The process-wide stop; it cannot be turned off. The app trips it from Esc
/// twice (the rest of `StopRelay` in MacBridge), the island's Stop button,
/// quitting and termination signals.
///
/// Tripping it sets the flag and runs the actions added with `onTrip`, on
/// the tripping thread, before `trip` returns and before any hook. The
/// command runner adds its input backend's stop there: the backend checks
/// its own atomic stop flag before every event, so no event goes out after
/// the trip even while a command is in flight and the rest of the stop
/// sequence still runs. The command runner also reads `isStopped` before
/// every line. The sequence then runs the registered hooks stage by stage,
/// in this order: release keys and mouse buttons, cancel model requests,
/// cancel waiting confirmations, clear the command queue, stop speaking,
/// clear drawings, stop Antigravity and the realtime session. Hooks of one
/// stage finish before the next stage starts.
///
/// The flag is guarded by a lock (AppCore uses Foundation only), so reading
/// it is atomic and costs well under a microsecond.
public final class StopSwitch: @unchecked Sendable {
    /// The one switch of this process.
    public static let shared = StopSwitch()

    /// The stop sequence after events stopped, in order.
    public enum Stage: Int, Hashable, Sendable, CaseIterable, Comparable {
        case releaseInput = 1
        case cancelModelRequests
        case cancelConfirmations
        case clearQueue
        case stopSpeech
        case clearDrawings
        case stopAgents

        public static func < (a: Stage, b: Stage) -> Bool { a.rawValue < b.rawValue }
    }

    public enum Reason: String, Hashable, Sendable {
        case doubleEscape = "double_escape"
        case stopButton = "stop_button"
        case takeover
        case quit
        case signal
    }

    /// Identifies a registered hook or trip action, for `remove(_:)`.
    public struct Token: Hashable, Sendable {
        let id: UInt64
        /// Nil for an action added with `onTrip`.
        let stage: Stage?
    }

    public typealias Hook = @Sendable () async -> Void
    /// Runs on the tripping thread inside `trip`: must not block or wait.
    public typealias TripAction = @Sendable () -> Void

    private let lock = NSLock()
    private var stopped = false
    private var reason: Reason?
    private var generation: UInt64 = 0
    private var nextID: UInt64 = 0
    private var hooks: [Stage: [(id: UInt64, hook: Hook)]] = [:]
    private var tripActions: [(id: UInt64, action: TripAction)] = []

    public init() {}

    /// True once tripped, until `rearm()`.
    public var isStopped: Bool { lock.withLock { stopped } }

    /// Why it was tripped, nil while armed.
    public var stopReason: Reason? { lock.withLock { reason } }

    /// Counts trips; a task started in one generation can tell that a stop
    /// happened since, even after a rearm.
    public var tripCount: UInt64 { lock.withLock { generation } }

    /// Adds a hook to a stage of the stop sequence.
    @discardableResult
    public func register(_ stage: Stage, _ hook: @escaping Hook) -> Token {
        lock.withLock {
            nextID += 1
            hooks[stage, default: []].append((nextID, hook))
            return Token(id: nextID, stage: stage)
        }
    }

    /// Adds an action that runs on the tripping thread, inside `trip`, after
    /// the flag is set and before `trip` returns or any hook runs (stopping
    /// the input backend without queueing). It must not block or wait.
    @discardableResult
    public func onTrip(_ action: @escaping TripAction) -> Token {
        lock.withLock {
            nextID += 1
            tripActions.append((nextID, action))
            return Token(id: nextID, stage: nil)
        }
    }

    /// How many hooks a stage has now (for checks that nothing piles up).
    public func hookCount(_ stage: Stage) -> Int {
        lock.withLock { hooks[stage]?.count ?? 0 }
    }

    public func remove(_ token: Token) {
        lock.withLock {
            if let stage = token.stage {
                hooks[stage]?.removeAll { $0.id == token.id }
            } else {
                tripActions.removeAll { $0.id == token.id }
            }
        }
    }

    /// Trips the switch now, from any thread (the key tap calls this). The
    /// flag is set and the trip actions have run before it returns; the
    /// hooks run in the returned task. A second trip while stopped does
    /// nothing and returns nil.
    @discardableResult
    public func trip(_ why: Reason) -> Task<Void, Never>? {
        let tripped: (actions: [TripAction], sequence: [[Hook]])? = lock.withLock {
            guard !stopped else { return nil }
            stopped = true
            reason = why
            generation += 1
            return (tripActions.map(\.action), Stage.allCases.map { stage in (hooks[stage] ?? []).map(\.hook) })
        }
        guard let tripped else { return nil }
        for action in tripped.actions { action() }
        let sequence = tripped.sequence
        return Task {
            for stage in sequence {
                await withTaskGroup(of: Void.self) { group in
                    for hook in stage { group.addTask { await hook() } }
                }
            }
        }
    }

    /// Trips the switch and waits for the whole stop sequence. False when it
    /// was already stopped.
    @discardableResult
    public func stop(_ why: Reason) async -> Bool {
        guard let task = trip(why) else { return false }
        await task.value
        return true
    }

    /// Arms it again for the next task. Only the user starting a new task
    /// does this.
    public func rearm() {
        lock.withLock {
            stopped = false
            reason = nil
        }
    }
}
