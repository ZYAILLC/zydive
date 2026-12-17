import Foundation

/// Races an async call against a timeout on the session clock without
/// waiting for the loser: a call that ignores cancellation (a confirmation
/// nobody answers, a judge that never replies) cannot hold the caller.
enum TimedCall {
    enum Outcome<T: Sendable>: Sendable {
        case value(T)
        case timedOut
        /// The calling task was cancelled.
        case cancelled
    }

    private final class Once<T: Sendable>: @unchecked Sendable {
        // @unchecked: all mutable state is guarded by `lock`.
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Outcome<T>, Never>?
        private var tasks: [Task<Void, Never>] = []
        private var early: Outcome<T>?

        func set(_ c: CheckedContinuation<Outcome<T>, Never>) {
            let resolved: Outcome<T>? = lock.withLock {
                if let early { return early }
                continuation = c
                return nil
            }
            if let resolved { c.resume(returning: resolved) }
        }

        func add(_ task: Task<Void, Never>) {
            let done = lock.withLock { () -> Bool in
                if continuation == nil, early != nil { return true }
                tasks.append(task)
                return false
            }
            if done { task.cancel() }
        }

        func resume(_ outcome: Outcome<T>) {
            let (c, pending) = lock.withLock { () -> (CheckedContinuation<Outcome<T>, Never>?, [Task<Void, Never>]) in
                guard early == nil else { return (nil, []) }
                early = outcome
                defer {
                    continuation = nil
                    tasks = []
                }
                return (continuation, tasks)
            }
            for t in pending { t.cancel() }
            c?.resume(returning: outcome)
        }
    }

    /// The value of `call`, or `.timedOut` after `timeout` seconds (nil: no
    /// limit), or `.cancelled` when the calling task is cancelled first.
    static func run<T: Sendable>(
        timeout: Double?, clock: any SessionClock, _ call: @escaping @Sendable () async -> T
    ) async -> Outcome<T> {
        let once = Once<T>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Outcome<T>, Never>) in
                once.set(continuation)
                once.add(Task { once.resume(.value(await call())) })
                if let timeout {
                    once.add(
                        Task {
                            do {
                                try await clock.sleep(seconds: timeout)
                                once.resume(.timedOut)
                            } catch {
                                // Cancelled: the call won.
                            }
                        })
                }
            }
        } onCancel: {
            once.resume(.cancelled)
        }
    }
}
