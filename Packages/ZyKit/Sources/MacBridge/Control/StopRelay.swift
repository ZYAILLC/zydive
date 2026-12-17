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
/// loop resets the input stop flag when a task starts or continues, which
/// changes its `epoch`); later triggers only set the input flag again and
/// return false. Whether input is stopped at the moment of the trigger does
/// not matter: a takeover stops input too, and Esc twice must still stop
/// everything then.
public final class StopRelay: Sendable {
    private struct Fired {
        /// The input epoch it last fired in; nil: not fired since `reset()`.
        var epoch: UInt64?
        var cause: StopCause?
    }

    private let input: InputStopSignal
    private let release: @Sendable () -> Void
    private let rest: @Sendable (StopCause) -> Void
    private let fired = Mutex(Fired())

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
        // The input flag first and unconditionally: even a repeated trigger
        // re-asserts it.
        input.stop()
        // Input allowed again since the last firing (a new task or a
        // continued one) means a new epoch, which Esc twice must be able to
        // stop as well, even when a takeover has stopped input meanwhile.
        let epoch = input.epoch
        let fire = fired.withLock { f -> Bool in
            if f.epoch == epoch { return false }
            f.epoch = epoch
            f.cause = cause
            return true
        }
        guard fire else { return false }
        release()
        rest(cause)
        return true
    }

    /// Fired, and input was not allowed again since.
    public var isTriggered: Bool {
        let epoch = input.epoch
        return fired.withLock { $0.epoch == epoch }
    }

    public var cause: StopCause? { fired.withLock { $0.cause } }

    /// A new task starts: stopping works again and input is allowed.
    public func reset() {
        fired.withLock { $0 = Fired() }
        input.reset()
    }
}
