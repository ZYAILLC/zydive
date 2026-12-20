// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// The frames of the current session: the newest masked frame, a short
/// history for the stale-frame check, and whether capture is held.
///
/// Frames arrive from a `ScreenSource` (only after masking finished). The
/// task loop waits here for a usable frame, for the screen to react to an
/// action, and for changes nobody asked for. Every wait runs on the session
/// clock and ends when the waiting task is cancelled.
public actor FrameStore {
    /// Frames kept for change and reaction checks.
    public static let keep = 32

    private let clock: any SessionClock
    public private(set) var latest: Frame?
    /// Oldest first, at most `keep`.
    public private(set) var recent: [Frame] = []
    public private(set) var history: FrameHistory
    /// Why capture is held, and since when; nil while frames flow.
    public private(set) var hold: (reason: HoldReason, since: Double)?
    /// Counts every update (frame, hold, resume, failure).
    public private(set) var version = 0

    private var consumer: Task<Void, Never>?
    private var waiters: [UInt64: CheckedContinuation<Void, Never>] = [:]
    private var timers: [UInt64: Task<Void, Never>] = [:]
    private var nextWaiter: UInt64 = 0

    /// `limits.staleMs` sets the age at which a frame can be stale.
    public init(clock: any SessionClock, limits: EngineLimits = EngineLimits()) {
        self.clock = clock
        history = FrameHistory(staleMs: limits.staleMs)
    }

    /// Takes the stale-frame age of `limits` (the task loop passes its own
    /// when a task starts). Frames already kept stay.
    public func apply(_ limits: EngineLimits) {
        history.staleMs = limits.staleMs
    }

    /// Reads `source.events` until the stream ends or `detach()`.
    public func attach(_ source: any ScreenSource) {
        consumer?.cancel()
        let events = source.events
        consumer = Task { [weak self] in
            for await event in events {
                guard let self else { return }
                await self.ingest(event)
            }
        }
    }

    public func detach() {
        consumer?.cancel()
        consumer = nil
    }

    /// One event from the screen source.
    public func ingest(_ event: ScreenEvent) {
        switch event {
        case .frame(let frame):
            latest = frame
            recent.append(frame)
            if recent.count > Self.keep { recent.removeFirst(recent.count - Self.keep) }
            history.record(frame)
            hold = nil
        case .held(let reason):
            if hold?.reason != reason { hold = (reason, clock.now()) }
        case .resumed:
            hold = nil
        case .failed:
            if hold == nil { hold = (.sourceGone, clock.now()) }
        }
        version += 1
        wakeAll()
    }

    /// Forget every frame (a new task with a new share scope).
    public func reset() {
        latest = nil
        recent = []
        history = FrameHistory(staleMs: history.staleMs)
        hold = nil
        version += 1
        wakeAll()
    }

    public var isHeld: Bool { hold != nil }

    /// Frames newer than `seq`, oldest first.
    public func frames(after seq: UInt32) -> [Frame] {
        recent.filter { $0.seq > seq }
    }

    /// The first frame newer than frame `seq`, captured at or after `time`,
    /// that shows a change (or an unknown one); nil when none arrived yet.
    public func change(afterSeq seq: UInt32, since time: Double = -.infinity) -> Frame? {
        recent.first { $0.seq > seq && $0.capturedAt >= time && Self.showsChange($0) }
    }

    /// Sequence number of the newest frame; 0 before the first.
    public var latestSeq: UInt32 { latest?.seq ?? 0 }

    /// Whether a frame shows any change: an empty rectangle is a heartbeat,
    /// nil is unknown and counts as a change.
    public static func showsChange(_ frame: Frame) -> Bool {
        frame.changed.map { !$0.isEmpty } ?? true
    }

    /// The stale-frame check for a command planned on frame `seq` that acts at `point`.
    public func isStale(seq: UInt32?, point: (x: Int, y: Int)?, radius: Int) -> Bool {
        history.isStale(seq: seq, now: clock.now(), point: point, radius: radius)
    }

    /// Waits until something newer than `version` arrived, or `timeout`
    /// seconds passed (nil: no limit), or the task is cancelled. Returns the
    /// version now.
    @discardableResult
    public func waitForUpdate(after version: Int, timeout: Double?) async -> Int {
        if self.version > version || Task.isCancelled { return self.version }
        if let timeout, timeout <= 0 { return self.version }
        nextWaiter += 1
        let id = nextWaiter
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                if Task.isCancelled {
                    continuation.resume()
                    return
                }
                waiters[id] = continuation
                if let timeout {
                    let clock = self.clock
                    timers[id] = Task { [weak self] in
                        do { try await clock.sleep(seconds: timeout) } catch { return }
                        await self?.finish(id)
                    }
                }
            }
        } onCancel: {
            Task { await self.finish(id) }
        }
        return self.version
    }

    /// Waits up to `timeout` seconds for a frame newer than `seq`, captured
    /// at or after `time`, that shows a change. Returns it, or nil.
    public func waitForChange(afterSeq seq: UInt32, since time: Double, timeout: Double) async -> Frame? {
        let end = clock.now() + timeout
        var seen = version
        while true {
            if let f = change(afterSeq: seq, since: time) { return f }
            let left = end - clock.now()
            if left <= 0 || Task.isCancelled { return nil }
            seen = await waitForUpdate(after: seen, timeout: left)
        }
    }

    /// Waits until no frame showing a change has arrived for `quiet`
    /// seconds, at most `timeout` seconds. A page that is still loading
    /// after a click keeps changing; planning on its first changed frame
    /// shows the model the old page.
    public func waitForQuiet(_ quiet: Double, timeout: Double) async {
        guard quiet > 0, timeout > 0 else { return }
        let end = clock.now() + timeout
        var seen = version
        while !Task.isCancelled {
            let lastChange = recent.last(where: Self.showsChange)?.capturedAt ?? -.infinity
            let now = clock.now()
            let left = min(lastChange + quiet - now, end - now)
            if left <= 0 { return }
            seen = await waitForUpdate(after: seen, timeout: left)
        }
    }

    private func finish(_ id: UInt64) {
        timers.removeValue(forKey: id)?.cancel()
        waiters.removeValue(forKey: id)?.resume()
    }

    private func wakeAll() {
        for id in Array(waiters.keys) { finish(id) }
    }
}
