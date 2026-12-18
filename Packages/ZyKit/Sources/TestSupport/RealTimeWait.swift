import Foundation

/// Polls `condition` every millisecond until it holds, at most `seconds` ×
/// 1000 times. For work that runs on other threads (a stream's end handler,
/// a task the test does not await), where a fixed number of yields is not
/// enough on a busy machine. The limit counts polls, not wall time: while
/// the test runner starves every task (CPU-heavy suites running in
/// parallel), the code under test and this wait stall together, so the
/// time spent starved never uses up the wait. Returns as soon as the
/// condition holds, so a generous limit costs nothing when all is well.
public func realTimeUntil(seconds: Double = 10, _ condition: () -> Bool) async -> Bool {
    for _ in 0..<max(1, Int(seconds * 1000)) {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(1))
    }
    return condition()
}
