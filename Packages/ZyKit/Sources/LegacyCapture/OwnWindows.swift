// Portions derived from Freefall (MIT). See NOTICE.
import CoreGraphics
import Foundation

/// This app's own windows as the click check and the capture filter see them.
/// AppKit state lives on the main thread, but commands run on the input queue
/// and the capture filter is built off the main thread, so neither can ask
/// main. The overlay publishes here instead and readers take a copy.
public enum OwnWindows {
    private static let lock = NSLock()
    private static var clickThrough: Set<Int> = []
    private static var takingClicks: [String: [CGRect]] = [:]

    /// Record whether window `number` ignores mouse events right now.
    public static func set(_ number: Int, ignoresMouseEvents: Bool) {
        guard number > 0 else { return }
        lock.lock()
        defer { lock.unlock() }
        if ignoresMouseEvents { clickThrough.insert(number) } else { clickThrough.remove(number) }
    }

    /// Parts of click-through windows that still take clicks (Quartz global
    /// points), e.g. the island, which turns mouse events on as soon as the
    /// pointer reaches it. Each `source` (the island, the drawings) keeps its
    /// own list.
    public static func setTakingClicks(_ rects: [CGRect], source: String = "pill") {
        lock.lock()
        defer { lock.unlock() }
        takingClicks[source] = rects
    }

    public static func snapshot() -> (clickThrough: Set<Int>, takingClicks: [CGRect]) {
        lock.lock()
        defer { lock.unlock() }
        return (clickThrough, takingClicks.keys.sorted().flatMap { takingClicks[$0] ?? [] })
    }

    /// The drawing layer's windows and whether frames may show them. Read by
    /// the capture filter. Hidden from the model unless the overlay says
    /// otherwise (only while explaining); every other own window is always
    /// left out of whole-display frames.
    private static var drawWindows: [UInt32] = []
    private static var drawVisible = false

    /// Posted (on the caller's thread) whenever `setDrawWindows` changes
    /// something, so a running whole-display capture rebuilds its filter.
    public static let drawWindowsChanged = Notification.Name("OwnWindows.drawWindowsChanged")

    public static func setDrawWindows(_ ids: [UInt32], visible: Bool) {
        lock.lock()
        let changed = drawWindows != ids || drawVisible != visible
        drawWindows = ids
        drawVisible = visible
        lock.unlock()
        if changed { NotificationCenter.default.post(name: drawWindowsChanged, object: nil) }
    }

    public static func drawLayer() -> (ids: [UInt32], visible: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (drawWindows, drawVisible)
    }
}

/// What the whole-display capture filter does with this app's own windows.
public enum OwnWindowFilter: Equatable, Sendable {
    /// Leave out this app, except these windows (the drawing layer).
    case excludeApp(except: [UInt32])
    /// Show this app's windows, except these.
    case excludeWindows([UInt32])

    /// `includeOwn`: the model may see this app's windows (never set by the
    /// capture: the island, settings and history are always left out).
    /// `drawVisible`: the model sees its own drawings (only while explaining).
    public static func choose(includeOwn: Bool, drawVisible: Bool, drawWindows: [UInt32]) -> OwnWindowFilter {
        switch (includeOwn, drawVisible) {
        case (false, true): return .excludeApp(except: drawWindows)
        case (false, false): return .excludeApp(except: [])
        case (true, true): return .excludeWindows([])
        case (true, false): return .excludeWindows(drawWindows)
        }
    }

    /// True when a window with this id ends up in the frames.
    public func shows(_ id: UInt32, isOurs: Bool) -> Bool {
        switch self {
        case .excludeApp(let except): return !isOurs || except.contains(id)
        case .excludeWindows(let ids): return !ids.contains(id)
        }
    }
}
