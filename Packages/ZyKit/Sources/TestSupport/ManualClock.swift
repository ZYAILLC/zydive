import AppCore
import Foundation
import Synchronization

/// A `SessionClock` that only moves when a test calls `advance(by:)`.
///
/// Sleepers wake in deadline order once time reaches their deadline, so a
/// 30-second confirmation timeout is tested by advancing 30 seconds, without
/// waiting. Cancelling a sleeping task wakes it with `CancellationError`.
public final class ManualClock: SessionClock {
    private struct Sleeper {
        let deadline: Double
        let order: UInt64
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var now: Double
        var nextID: UInt64 = 0
        var sleepers: [UInt64: Sleeper] = [:]
        /// Sleep calls cancelled before their continuation was stored.
        var cancelledEarly: Set<UInt64> = []
    }

    private let state: Mutex<State>

    public init(start: Double = 0) {
        state = Mutex(State(now: start))
    }

    public func now() -> Double { state.withLock { $0.now } }

    /// Number of tasks currently suspended in `sleep(seconds:)`.
    public var sleeperCount: Int { state.withLock { $0.sleepers.count } }

    public func sleep(seconds: Double) async throws {
        try Task.checkCancellation()
        let id = state.withLock { s -> UInt64 in
            s.nextID += 1
            return s.nextID
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let immediate: Result<Void, any Error>? = state.withLock { s in
                    if s.cancelledEarly.remove(id) != nil { return .failure(CancellationError()) }
                    guard seconds > 0 else { return .success(()) }
                    s.sleepers[id] = Sleeper(deadline: s.now + seconds, order: id, continuation: continuation)
                    return nil
                }
                if let immediate { continuation.resume(with: immediate) }
            }
        } onCancel: {
            let sleeper = state.withLock { s -> Sleeper? in
                if let sleeper = s.sleepers.removeValue(forKey: id) { return sleeper }
                s.cancelledEarly.insert(id)
                return nil
            }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Moves time forward and wakes every sleeper whose deadline has passed,
    /// earliest first.
    public func advance(by seconds: Double) {
        let due = state.withLock { s -> [Sleeper] in
            s.now += max(0, seconds)
            let now = s.now
            let due = s.sleepers.values.filter { $0.deadline <= now }
                .sorted { ($0.deadline, $0.order) < ($1.deadline, $1.order) }
            for sleeper in due { s.sleepers.removeValue(forKey: sleeper.order) }
            return due
        }
        for sleeper in due { sleeper.continuation.resume() }
    }

    /// Waits until at least `count` tasks are suspended in
    /// `sleep(seconds:)`, so a test can advance time exactly after the code
    /// under test started waiting. Yields first (`maxYields` times, no real
    /// sleeps); on a busy machine the code under test may need real time to
    /// get there, so it then polls every millisecond for up to
    /// `timeout` seconds of real time before giving up.
    public func waitForSleepers(_ count: Int, maxYields: Int = 100_000, timeout: Double = 10) async -> Bool {
        for _ in 0..<maxYields {
            if sleeperCount >= count { return true }
            await Task.yield()
        }
        let end = ContinuousClock.now + .milliseconds(Int(timeout * 1000))
        while ContinuousClock.now < end {
            if sleeperCount >= count { return true }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return sleeperCount >= count
    }

}
