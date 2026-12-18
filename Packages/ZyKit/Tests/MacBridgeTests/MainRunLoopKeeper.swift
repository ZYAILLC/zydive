import CoreFoundation
import Foundation

/// Keeps the test process alive while AppKit handles events in it.
///
/// Swift Testing runs main-actor work from one `CFRunLoopRun` on the main
/// thread, and the process exits as soon as that call returns. Once AppKit
/// has pulled events for this process (a click on a test window, say),
/// HIToolbox wakes the main thread for each new event with a block that
/// stops the main run loop, meant to end AppKit's own wait for an event.
/// When no such wait is running, the block stops that outer loop instead:
/// the process exits with status 0 between two tests, the rest of the run
/// never happens, and nothing reports it. Installed, the main thread goes
/// on running the loop whenever the outer run ends; the test run still
/// ends the process itself when it is done.
enum MainRunLoopKeeper {
    nonisolated(unsafe) private static var installed = false
    /// Runs of the main run loop in progress (main thread only); 1 for the
    /// outer one the tests are called from.
    nonisolated(unsafe) private static var depth = 1

    /// Call on the main thread, from a test (inside the outer run).
    static func install() {
        guard !installed else { return }
        installed = true
        let activities = CFRunLoopActivity.entry.rawValue | CFRunLoopActivity.exit.rawValue
        let observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, 0) { _, activity in
            if activity == .entry {
                depth += 1
                return
            }
            depth -= 1
            guard depth == 0 else { return }
            while true {
                if CFRunLoopRunInMode(.defaultMode, 1e10, false) == .finished { usleep(10_000) }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }
}
