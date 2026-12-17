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
///
/// A takeover and a stop set the same flag. `epoch` counts the resets, so
/// `StopRelay` can tell "input was allowed again since I fired" from "input
/// is stopped now", whichever path stopped it.
public final class InputStopSignal: Sendable {
    private let stopped = Atomic<Bool>(false)
    private let resets = Atomic<UInt64>(0)

    public init() {}

    public func stop() { stopped.store(true, ordering: .sequentiallyConsistent) }

    /// Allows input again; called when a task starts or continues.
    public func reset() {
        resets.wrappingAdd(1, ordering: .sequentiallyConsistent)
        stopped.store(false, ordering: .sequentiallyConsistent)
    }

    public var isStopped: Bool { stopped.load(ordering: .sequentiallyConsistent) }

    /// How many times input was allowed again; changes with every `reset()`.
    public var epoch: UInt64 { resets.load(ordering: .sequentiallyConsistent) }
}
