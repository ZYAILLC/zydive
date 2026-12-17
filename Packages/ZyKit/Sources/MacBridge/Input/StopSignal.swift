import Foundation
import Synchronization

/// The stop flag of the input path.
///
/// `stop()` may be called from any thread (double Esc, a takeover, the task
/// being cancelled) and takes effect at once: the input path checks the flag
/// before every event it sends, so nothing waits behind a queue. Releasing
/// held keys and buttons is still allowed while stopped. The flag stays set
/// until the next task calls `reset()`, so a command that was already on its
/// way when the user stopped never runs.
public final class InputStopSignal: Sendable {
    private let stopped = Atomic<Bool>(false)

    public init() {}

    public func stop() { stopped.store(true, ordering: .sequentiallyConsistent) }

    /// Allows input again; called when a new task starts.
    public func reset() { stopped.store(false, ordering: .sequentiallyConsistent) }

    public var isStopped: Bool { stopped.load(ordering: .sequentiallyConsistent) }
}
