import AppCore
import AppKit

/// What placement needs from an `NSScreen`, as plain values so the math is
/// tested with made-up displays. Rectangles are global Cocoa coordinates
/// (origin at the primary screen's bottom-left).
public struct ScreenMetrics: Sendable, Equatable {
    public var displayID: UInt32
    public var frame: CGRect
    public var visibleFrame: CGRect
    public var safeAreaTop: CGFloat
    public var auxiliaryTopLeft: CGRect?
    public var auxiliaryTopRight: CGRect?

    @MainActor public init(_ screen: NSScreen) {
        displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
        frame = screen.frame
        visibleFrame = screen.visibleFrame
        safeAreaTop = screen.safeAreaInsets.top
        auxiliaryTopLeft = screen.auxiliaryTopLeftArea
        auxiliaryTopRight = screen.auxiliaryTopRightArea
    }

    public init(
        displayID: UInt32 = 1, frame: CGRect, visibleFrame: CGRect, safeAreaTop: CGFloat = 0,
        auxiliaryTopLeft: CGRect? = nil, auxiliaryTopRight: CGRect? = nil
    ) {
        self.displayID = displayID
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.safeAreaTop = safeAreaTop
        self.auxiliaryTopLeft = auxiliaryTopLeft
        self.auxiliaryTopRight = auxiliaryTopRight
    }

    /// Height of the menu bar strip while it shows (0 when it is hidden).
    public var menuBarHeight: CGFloat { max(0, frame.maxY - visibleFrame.maxY) }

    /// A 14-inch MacBook screen with its 185 × 32 pt notch (measured).
    public static let notchedLaptop = ScreenMetrics(
        frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), visibleFrame: CGRect(x: 0, y: 0, width: 1728, height: 1085),
        safeAreaTop: 32, auxiliaryTopLeft: CGRect(x: 0, y: 1085, width: 771.5, height: 32),
        auxiliaryTopRight: CGRect(x: 956.5, y: 1085, width: 771.5, height: 32))

    /// An external 2560 × 1440 display without a notch, right of the laptop.
    public static let external = ScreenMetrics(
        displayID: 2, frame: CGRect(x: 1728, y: 0, width: 2560, height: 1440),
        visibleFrame: CGRect(x: 1728, y: 0, width: 2560, height: 1415))
}

/// Where and how big the island is on one screen. Points inside the panel
/// are SwiftUI's: origin at the top-left.
public struct IslandLayout: Equatable, Sendable {
    public enum Style: String, Sendable { case notch, capsule }

    public var style: Style
    /// Notch size; zero for the capsule.
    public var notchWidth: CGFloat
    public var notchHeight: CGFloat
    /// From the panel's top edge to the island's top edge.
    public var topInset: CGFloat
    /// The panel never changes size; the island changes inside it.
    public var panelSize: CGSize
    /// Tallest the island may grow before its content scrolls.
    public var maxHeight: CGFloat

    public static let sidePadding: CGFloat = 16
    /// Room kept free on each side of the notch.
    public static let notchMargin: CGFloat = 50
    public static let capsuleTop: CGFloat = 12
    public static let capsuleRadius: CGFloat = 22
    public static let notchRadius: CGFloat = 26
    /// Top row height of the capsule (and of the design's notch mock-ups).
    public static let capsuleHeaderHeight: CGFloat = 44
    /// Transparent margin around the island for its shadow.
    public static let shadowPad: CGFloat = 48
    /// Share of the screen height the island may take.
    public static let maxHeightShare: CGFloat = 0.6

    public init(
        style: Style, notchWidth: CGFloat, notchHeight: CGFloat, topInset: CGFloat, panelSize: CGSize,
        maxHeight: CGFloat
    ) {
        self.style = style
        self.notchWidth = notchWidth
        self.notchHeight = notchHeight
        self.topInset = topInset
        self.panelSize = panelSize
        self.maxHeight = maxHeight
    }

    public var isNotch: Bool { style == .notch }

    /// The island's width for `phase`. Under a notch at least the notch plus
    /// `notchMargin` on each side; the idle capsule is `IslandSize.capsule`.
    public func width(for phase: IslandPhase) -> CGFloat {
        let design = CGFloat(phase.size.width)
        switch style {
        case .notch: return max(notchWidth + 2 * Self.notchMargin, design)
        case .capsule: return phase == .idle ? CGFloat(IslandSize.capsule.width) : design
        }
    }

    /// Height of the top row: the notch's height, so the row sits beside it.
    public var headerHeight: CGFloat { isNotch ? notchHeight : Self.capsuleHeaderHeight }

    /// Free width on each side of the notch for the top row's content.
    public func sideWidth(for phase: IslandPhase) -> CGFloat {
        let w = width(for: phase)
        guard isNotch else { return w - 2 * Self.sidePadding }
        return max(0, (w - notchWidth) / 2 - Self.sidePadding - 6)
    }

    /// Bottom corner radius (the top corners are square under a notch).
    public func cornerRadius(height: CGFloat) -> CGFloat {
        min(isNotch ? Self.notchRadius : Self.capsuleRadius, height / 2)
    }
}

public enum IslandPlacement {
    /// The notch in global Cocoa coordinates, or nil for a screen without
    /// one. The auxiliary areas are taken as global when they lie inside the
    /// screen frame, else as relative to the screen's origin.
    public static func notchRect(_ m: ScreenMetrics) -> CGRect? {
        guard m.safeAreaTop > 0, var l = m.auxiliaryTopLeft, var r = m.auxiliaryTopRight else { return nil }
        let inside = m.frame.insetBy(dx: -0.5, dy: -0.5)
        if !(inside.contains(CGPoint(x: l.midX, y: l.midY)) && inside.contains(CGPoint(x: r.midX, y: r.midY))) {
            l = l.offsetBy(dx: m.frame.minX, dy: m.frame.minY)
            r = r.offsetBy(dx: m.frame.minX, dy: m.frame.minY)
        }
        let width = r.minX - l.maxX
        guard width > 0 else { return nil }
        return CGRect(x: l.maxX, y: m.frame.maxY - m.safeAreaTop, width: width, height: m.safeAreaTop)
    }

    public static func layout(for m: ScreenMetrics) -> IslandLayout {
        let widest = CGFloat(IslandSize.allCases.map(\.width).max() ?? 520)
        let maxHeight = (m.frame.height * IslandLayout.maxHeightShare).rounded(.down)
        let pad = IslandLayout.shadowPad
        if let n = notchRect(m) {
            let w = max(widest, n.width + 2 * IslandLayout.notchMargin)
            return IslandLayout(
                style: .notch, notchWidth: n.width, notchHeight: n.height, topInset: 0,
                panelSize: CGSize(width: w + 2 * pad, height: maxHeight + pad), maxHeight: maxHeight)
        }
        let top = m.menuBarHeight + IslandLayout.capsuleTop
        return IslandLayout(
            style: .capsule, notchWidth: 0, notchHeight: 0, topInset: top,
            panelSize: CGSize(width: widest + 2 * pad, height: top + maxHeight + pad), maxHeight: maxHeight)
    }

    /// Centre line of the island: the notch's, or the screen's.
    public static func centerX(_ m: ScreenMetrics) -> CGFloat { notchRect(m)?.midX ?? m.frame.midX }

    /// Panel frame, global Cocoa coordinates: its top edge on the screen's
    /// top edge, centred on the notch, kept on the screen.
    public static func panelFrame(_ m: ScreenMetrics, _ l: IslandLayout) -> CGRect {
        var x = (centerX(m) - l.panelSize.width / 2).rounded()
        x = min(max(x, m.frame.minX), m.frame.maxX - l.panelSize.width)
        return CGRect(x: x, y: m.frame.maxY - l.panelSize.height, width: l.panelSize.width, height: l.panelSize.height)
    }

    /// The island's frame in global Cocoa coordinates from its frame inside
    /// the panel (top-left origin, as SwiftUI reports it).
    public static func islandFrame(panel: CGRect, local: CGRect) -> CGRect {
        CGRect(x: panel.minX + local.minX, y: panel.maxY - local.maxY, width: local.width, height: local.height)
    }

    /// Cocoa global rect -> Quartz global rect (origin at the primary display's top-left).
    public static func quartz(_ r: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    /// Whether `p` (global Cocoa) is inside the island's visible shape:
    /// square top corners and rounded bottom ones under a notch, all four
    /// rounded for the capsule. `slop` widens the shape a little so a click
    /// on its very edge still lands on the island.
    public static func hit(_ p: CGPoint, island r: CGRect, layout l: IslandLayout, slop: CGFloat = 2) -> Bool {
        guard !r.isNull, !r.isEmpty else { return false }
        let rect = r.insetBy(dx: -slop, dy: -slop)
        guard rect.contains(p) else { return false }
        let radius = l.cornerRadius(height: r.height) + slop
        // Cocoa y-up: the bottom corners are at minY.
        let left = p.x < rect.minX + radius
        let right = p.x > rect.maxX - radius
        let bottom = p.y < rect.minY + radius
        let top = !l.isNotch && p.y > rect.maxY - radius
        guard (left || right) && (bottom || top) else { return true }
        let cx = left ? rect.minX + radius : rect.maxX - radius
        let cy = bottom ? rect.minY + radius : rect.maxY - radius
        return hypot(p.x - cx, p.y - cy) <= radius
    }
}
