import AppCore

/// The controllable clock every loop, timeout and takeover test uses.
///
/// Time only moves when the test calls `advance(by:)`; sleepers wake in
/// deadline order. A 30-second confirmation timeout is tested by advancing
/// 30 seconds, never by really waiting. See `ManualClock` for the details.
public typealias TestClock = ManualClock

extension ManualClock {
    /// Advances in steps of `step` seconds until `seconds` have passed,
    /// yielding between steps so tasks woken by one step can start their
    /// next sleep before the following step. Use it when the code under test
    /// sleeps repeatedly (polling, retries) rather than once.
    public func advance(by seconds: Double, step: Double) async {
        precondition(step > 0, "step must be positive")
        var left = seconds
        while left > 1e-9 {
            let delta = min(step, left)
            advance(by: delta)
            left -= delta
            for _ in 0..<50 { await Task.yield() }
        }
    }
}
