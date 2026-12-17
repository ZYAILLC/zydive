// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// Time for one session, in seconds since the session started.
///
/// Everything that waits or measures (confirmation timeouts, stale frames,
/// takeover detection, round limits) goes through this protocol, so tests can
/// drive time by hand instead of really waiting.
public protocol SessionClock: Sendable {
    /// Seconds since the clock started.
    func now() -> Double

    /// Suspends for `seconds` of this clock's time. Throws `CancellationError`
    /// when the calling task is cancelled.
    func sleep(seconds: Double) async throws
}

extension SessionClock {
    /// Milliseconds elapsed since `t` (a value from `now()`).
    public func ms(since t: Double) -> Double { (now() - t) * 1000 }
}

/// The real clock: monotonic uptime, unaffected by wall-clock changes.
public final class SystemSessionClock: SessionClock {
    private let start: UInt64

    public init() { start = DispatchTime.now().uptimeNanoseconds }
    public init(startNanos: UInt64) { start = startNanos }

    public func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds &- start) / 1e9 }

    public func sleep(seconds: Double) async throws {
        guard seconds > 0 else {
            try Task.checkCancellation()
            return
        }
        try await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
    }

    /// A host-time instant (mach_absolute_time ticks, as ScreenCaptureKit's
    /// display time) on this clock; nil before the clock started.
    public func at(hostTicks: UInt64) -> Double? {
        var tb = mach_timebase_info_data_t()
        guard mach_timebase_info(&tb) == 0, tb.denom != 0 else { return nil }
        let nanos = UInt64((Double(hostTicks) * Double(tb.numer) / Double(tb.denom)).rounded())
        return at(uptimeNanos: nanos)
    }

    /// An uptime instant in nanoseconds (DispatchTime's) on this clock; nil before the clock started.
    public func at(uptimeNanos: UInt64) -> Double? {
        uptimeNanos >= start ? Double(uptimeNanos - start) / 1e9 : nil
    }
}
