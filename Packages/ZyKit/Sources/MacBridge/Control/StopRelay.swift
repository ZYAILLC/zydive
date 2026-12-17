import AppCore
import Foundation
import Synchronization

/// Why everything stopped.
public enum StopCause: String, Hashable, Sendable {
    /// Esc pressed twice within a second.
    case doubleEscape
    /// The user's extra stop shortcut.
    case stopShortcut
    /// The island's stop button.
    case stopButton
    /// The process is quitting or got SIGINT, SIGTERM or SIGHUP.
    case exiting
}

/// The first two steps of stopping everything, done from whichever thread
/// noticed the stop, without queueing: the input stop flag is set (no
/// further event goes out, only releases), then held keys and buttons are
/// let go. Then `rest` runs, which hands over to the rest of the stop order
/// (cancel the model request, pending confirmations and the queue, stop
/// speech, clear drawings, end agy and the realtime session).
///
/// Fires once until `reset()`, or until input was allowed again (the task
/// loop resets the input stop flag when a task starts or continues);
/// later triggers only set the input flag again and return false.
public final class StopRelay: Sendable {
    private let input: InputStopSignal
    private let release: @Sendable () -> Void
    private let rest: @Sendable (StopCause) -> Void
    private let fired = Atomic<Bool>(false)
    private let lastCause = Mutex<StopCause?>(nil)

    /// - Parameters:
    ///   - input: the input path's stop flag.
    ///   - release: lets go of held keys and buttons (for example
    ///     `{ Task { await backend.releaseAll() } }`); must not block.
    ///   - rest: the remaining stop steps.
    public init(
        input: InputStopSignal, release: @escaping @Sendable () -> Void,
        rest: @escaping @Sendable (StopCause) -> Void = { _ in }
    ) {
        self.input = input
        self.release = release
        self.rest = rest
    }

    /// Stops everything. True when this call did it (the first since `reset()`).
    @discardableResult
    public func trigger(_ cause: StopCause) -> Bool {
        // Input allowed again since the last firing: a new task or a
        // continued one, which Esc twice must be able to stop as well.
        let allowedAgain = !input.isStopped
        // The input flag first and unconditionally: even a repeated trigger
        // re-asserts it.
        input.stop()
        if allowedAgain { fired.store(false, ordering: .sequentiallyConsistent) }
        let (exchanged, _) = fired.compareExchange(expected: false, desired: true, ordering: .sequentiallyConsistent)
        guard exchanged else { return false }
        lastCause.withLock { $0 = cause }
        release()
        rest(cause)
        return true
    }

    public var isTriggered: Bool { fired.load(ordering: .sequentiallyConsistent) }

    public var cause: StopCause? { lastCause.withLock { $0 } }

    /// A new task starts: stopping works again and input is allowed.
    public func reset() {
        lastCause.withLock { $0 = nil }
        fired.store(false, ordering: .sequentiallyConsistent)
        input.reset()
    }
}
