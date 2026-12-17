import AppCore
import Foundation
import Synchronization

/// Lets go of a key or mouse button held longer than the hold limit (10 s),
/// whatever the mode, even when no further command comes (a model that
/// stopped answering, a stuck task). The button goes up where it went down.
///
/// Looks every `watchInterval` seconds of the session clock, and exactly at
/// a known deadline, on the input queue (through the backend's actor), so it
/// never races a command. A hold it did not see start (background mode)
/// counts as started one interval before it was first seen, so nothing stays
/// held past the limit. Start it when a task starts and stop it when the
/// task ends.
public final class HoldWatchdog: Sendable {
    private let backend: MacInputBackend
    private let link: TakeoverLink
    private let clock: any SessionClock
    private let interval: Double
    private let onRelease: @Sendable ([String]) -> Void
    private let task = Mutex<Task<Void, Never>?>(nil)

    init(
        backend: MacInputBackend, link: TakeoverLink, clock: any SessionClock, interval: Double,
        onRelease: @escaping @Sendable ([String]) -> Void
    ) {
        self.backend = backend
        self.link = link
        self.clock = clock
        self.interval = max(0.01, interval)
        self.onRelease = onRelease
    }

    deinit { task.withLock { $0?.cancel() } }

    /// Starts looking (again); a running watch is replaced.
    public func start() {
        let next = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let wait = await self.checkOnce()
                do {
                    try await self.clock.sleep(seconds: wait)
                } catch {
                    return
                }
            }
        }
        task.withLock {
            $0?.cancel()
            $0 = next
        }
    }

    public func stop() {
        task.withLock {
            $0?.cancel()
            $0 = nil
        }
    }

    public var isRunning: Bool { task.withLock { $0 != nil } }

    /// One look: lets go of a hold past its limit. Returns how long to wait
    /// before the next look.
    @discardableResult
    func checkOnce() async -> Double {
        let sweep = await Self.sweep(backend, link: link, lateBy: interval)
        if !sweep.released.isEmpty { onRelease(sweep.released) }
        guard let deadline = sweep.deadline else { return interval }
        return min(interval, max(0, deadline - clock.now()))
    }

    /// Runs on the backend's input queue.
    private static func sweep(_ backend: isolated MacInputBackend, link: TakeoverLink, lateBy: Double) -> HoldSweep {
        link.path?.sweepHolds(lateBy: lateBy) ?? HoldSweep(released: [], deadline: nil)
    }
}

/// The takeover path, handed from the backend's initializer to the watchdog.
final class TakeoverLink: @unchecked Sendable {
    // @unchecked: `path` is written once, inside `MacInputBackend.init`
    // before the backend is shared, and afterwards used only on the input
    // queue (by the backend, and by the watchdog through the backend's actor).
    nonisolated(unsafe) var path: TakeoverInput?
}
