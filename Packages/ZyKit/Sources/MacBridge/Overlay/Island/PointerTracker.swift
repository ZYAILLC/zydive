// Portions derived from Freefall (MIT). See NOTICE.
import AppKit
import LegacyCapture

/// How often to look at the pointer. Fast (60 Hz) only while the pointer
/// is on or near the island, or anywhere along the top of its screen where
/// it is heading for the island; slow (10 Hz) everywhere else, so an idle
/// island costs next to nothing.
public enum PointerPolicy {
    public static let fastInterval: TimeInterval = 1.0 / 60
    public static let slowInterval: TimeInterval = 0.1
    /// Distance around the island that counts as near.
    public static let nearMargin: CGFloat = 120
    /// Height of the band along the top of the screen that counts as near.
    public static let topBand: CGFloat = 90

    /// - Parameters:
    ///   - pointer, island, screen: global Cocoa coordinates.
    public static func interval(pointer: CGPoint, island: CGRect, screen: CGRect) -> TimeInterval {
        if !island.isNull, island.insetBy(dx: -nearMargin, dy: -nearMargin).contains(pointer) { return fastInterval }
        let band = CGRect(x: screen.minX, y: screen.maxY - topBand, width: screen.width, height: topBand + 1)
        return band.contains(pointer) ? fastInterval : slowInterval
    }
}

/// A window whose mouse handling the tracker switches. `IslandPanel` is one.
@MainActor public protocol ClickThroughWindow: AnyObject {
    var ignoresMouseEvents: Bool { get set }
    var windowNumber: Int { get }
}

extension NSWindow: ClickThroughWindow {}

/// The island's shape right now, global Cocoa coordinates.
public struct IslandShape: Equatable, Sendable {
    public var frame: CGRect
    public var layout: IslandLayout
    /// The screen the island is on (for the top band).
    public var screen: CGRect

    public init(frame: CGRect, layout: IslandLayout, screen: CGRect) {
        self.frame = frame
        self.layout = layout
        self.screen = screen
    }
}

/// Makes the island's window take clicks only over the visible island.
///
/// Each tick reads the pointer: over the island the window takes mouse
/// events, anywhere else it ignores them so clicks fall through to the app
/// below. The shape is also published for the click checks
/// (`OwnWindows.setTakingClicks`), so a task that must click under the
/// island knows it is covered. The next tick comes sooner while the pointer
/// is near (`PointerPolicy`).
@MainActor
public final class PointerTracker {
    public static let ownWindowsSource = "island"

    private let window: any ClickThroughWindow
    private let pointer: () -> CGPoint
    private let shape: () -> IslandShape?
    private let primaryHeight: () -> CGFloat
    /// Called with true when the pointer enters the island, false when it leaves.
    public var onHover: ((Bool) -> Void)?
    /// Called after every tick (the presenter's timers ride on it).
    public var onTick: (() -> Void)?

    public private(set) var hovering = false
    public private(set) var interval: TimeInterval = PointerPolicy.slowInterval
    private var timer: Timer?

    public init(
        window: any ClickThroughWindow, pointer: @escaping () -> CGPoint = { NSEvent.mouseLocation },
        shape: @escaping () -> IslandShape?,
        primaryHeight: @escaping () -> CGFloat = { NSScreen.screens.first?.frame.height ?? 0 }
    ) {
        self.window = window
        self.pointer = pointer
        self.shape = shape
        self.primaryHeight = primaryHeight
    }

    /// Starts ticking on the main run loop (common modes, so it keeps going
    /// while a menu is open).
    public func start() {
        tick()
        schedule()
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
        OwnWindows.setTakingClicks([], source: Self.ownWindowsSource)
    }

    public var isRunning: Bool { timer != nil }

    /// Looks at the pointer once. Returns the interval until the next look.
    @discardableResult
    public func tick() -> TimeInterval {
        let p = pointer()
        let s = shape()
        let over = s.map { IslandPlacement.hit(p, island: $0.frame, layout: $0.layout) } ?? false
        if window.ignoresMouseEvents == over { window.ignoresMouseEvents = !over }
        OwnWindows.set(window.windowNumber, ignoresMouseEvents: window.ignoresMouseEvents)
        let rects = s.map { [IslandPlacement.quartz($0.frame, primaryHeight: primaryHeight())] } ?? []
        OwnWindows.setTakingClicks(rects, source: Self.ownWindowsSource)
        if over != hovering {
            hovering = over
            onHover?(over)
        }
        onTick?()
        let next = s.map { PointerPolicy.interval(pointer: p, island: $0.frame, screen: $0.screen) }
            ?? PointerPolicy.slowInterval
        if next != interval {
            interval = next
            if timer != nil { schedule() }
        }
        return next
    }

    private func schedule() {
        timer?.invalidate()
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.tick() }
        }
        t.tolerance = interval * 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
}
