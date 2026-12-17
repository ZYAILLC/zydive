// Portions derived from Freefall (MIT). See NOTICE.
import CoreGraphics
import Foundation

/// ZyDive's own windows as other code (click checks, capture filter) sees
/// them. The island publishes here; readers take a copy under the lock.
enum OwnWindows {
    nonisolated(unsafe) private static var clickThrough: Set<Int> = []
    nonisolated(unsafe) private static var takingClicks: [String: [CGRect]] = [:]
    nonisolated(unsafe) private static var excluded: Set<UInt32> = []
    private static let lock = NSLock()

    /// Record whether window `number` ignores mouse events right now.
    static func set(_ number: Int, ignoresMouseEvents: Bool) {
        guard number > 0 else { return }
        lock.withLock {
            if ignoresMouseEvents { clickThrough.insert(number) } else { clickThrough.remove(number) }
        }
    }

    /// Parts of click-through windows that take clicks (Quartz global
    /// points): the island shape, which turns mouse events on as soon as the
    /// pointer reaches it.
    static func setTakingClicks(_ rects: [CGRect], source: String = "island") {
        lock.withLock { takingClicks[source] = rects }
    }

    /// Windows that must never appear in a frame sent to a model.
    static func setExcluded(_ ids: [UInt32]) {
        lock.withLock { excluded = Set(ids) }
    }

    static func snapshot() -> (clickThrough: Set<Int>, takingClicks: [CGRect], excluded: Set<UInt32>) {
        lock.withLock { (clickThrough, takingClicks.keys.sorted().flatMap { takingClicks[$0] ?? [] }, excluded) }
    }
}
