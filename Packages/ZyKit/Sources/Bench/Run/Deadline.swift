import AppCore
import Foundation

/// Runs async work against a time limit on a session clock.
enum Deadline {
    /// The value of `work`, or nil when `seconds` of `clock` time pass first
    /// (the work is then cancelled).
    static func race<T: Sendable>(
        _ seconds: Double, clock: any SessionClock, _ work: @escaping @Sendable () async -> T
    ) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await work() }
            group.addTask {
                try? await clock.sleep(seconds: seconds)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// Polls `condition` every `step` seconds of `clock` until it holds or
    /// `seconds` pass. True when it held.
    static func poll(
        _ seconds: Double, step: Double = 0.01, clock: any SessionClock, _ condition: @Sendable () async -> Bool
    ) async -> Bool {
        let end = clock.now() + seconds
        while clock.now() < end {
            if await condition() { return true }
            try? await clock.sleep(seconds: step)
            if Task.isCancelled { break }
        }
        return await condition()
    }
}
