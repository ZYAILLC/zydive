import Foundation

/// Waits on real time, polling every millisecond, until `condition` holds or
/// `seconds` pass. For work that runs on other threads (a stream's end
/// handler, a task the test does not await), where a fixed number of yields
/// is not enough on a busy machine. Returns as soon as the condition holds,
/// so a generous limit costs nothing when the machine is idle.
public func realTimeUntil(seconds: Double = 10, _ condition: () -> Bool) async -> Bool {
    let end = ContinuousClock.now + .milliseconds(Int(seconds * 1000))
    while ContinuousClock.now < end {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(1))
    }
    return condition()
}
