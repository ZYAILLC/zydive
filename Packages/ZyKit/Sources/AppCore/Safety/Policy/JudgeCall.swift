import Foundation

/// One risk question to the judge, raced against a timeout on the session
/// clock. Whatever comes first wins; the loser is cancelled and its result
/// ignored, so a judge that never answers cannot hold the gate.
enum JudgeCall {
    enum Outcome: Sendable, Equatable {
        case answer(JudgeAnswer)
        /// The judge did not answer in time.
        case timedOut
        /// The judge threw (network, refusal, an answer it could not parse).
        case failed
        /// The judge answered with a score that is not a number in 0...1.
        case malformed
    }

    /// Resumes a continuation once, whichever side gets there first.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Outcome, Never>?
        private var tasks: [Task<Void, Never>] = []

        init(_ continuation: CheckedContinuation<Outcome, Never>) { self.continuation = continuation }

        func add(_ task: Task<Void, Never>) {
            let finished = lock.withLock { () -> Bool in
                if continuation == nil { return true }
                tasks.append(task)
                return false
            }
            if finished { task.cancel() }
        }

        func resume(_ outcome: Outcome) {
            let (c, pending) = lock.withLock { () -> (CheckedContinuation<Outcome, Never>?, [Task<Void, Never>]) in
                defer {
                    continuation = nil
                    tasks = []
                }
                return (continuation, tasks)
            }
            guard let c else { return }
            for t in pending { t.cancel() }
            c.resume(returning: outcome)
        }
    }

    static func ask(
        _ judge: any Judge, _ question: JudgeQuestion, context: JudgeContext, timeout: Double, clock: any SessionClock
    ) async -> Outcome {
        let box = Box()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Outcome, Never>) in
                let once = Once(continuation)
                box.set(once)
                once.add(
                    Task {
                        do {
                            let answer = try await judge.ask(question, context: context)
                            once.resume(answer.isUsable ? .answer(answer) : .malformed)
                        } catch {
                            once.resume(.failed)
                        }
                    })
                once.add(
                    Task {
                        do {
                            try await clock.sleep(seconds: timeout)
                            once.resume(.timedOut)
                        } catch {
                            // Cancelled: the judge answered first.
                        }
                    })
            }
        } onCancel: {
            box.get()?.resume(.failed)
        }
    }

    /// Hands the resumer to the cancellation handler.
    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var once: Once?
        private var cancelled = false

        func set(_ o: Once) {
            let late = lock.withLock { () -> Bool in
                once = o
                return cancelled
            }
            if late { o.resume(.failed) }
        }

        func get() -> Once? {
            lock.withLock {
                cancelled = true
                return once
            }
        }
    }
}
