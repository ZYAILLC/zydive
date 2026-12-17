import AppKit

/// The island states this spike draws. `input` is the expanded state the
/// idle island opens into; it holds the only text field.
enum IslandState: String, CaseIterable, Codable, Sendable {
    case idle, input, listening, acting, confirm

    /// Width from the design (points).
    var designWidth: CGFloat {
        switch self {
        case .idle: 290
        case .input: 480
        case .listening: 520
        case .acting, .confirm: 470
        }
    }

    /// A task is running: the island must not move to another screen.
    var isTask: Bool { self == .listening || self == .acting || self == .confirm }

    /// The four states the spike cycles through.
    static let cycle: [IslandState] = [.idle, .listening, .acting, .confirm]
}

/// What the placement code needs from an `NSScreen`, as plain values so the
/// math can be tested with synthetic displays.
struct ScreenMetrics: Sendable, Equatable {
    var name: String
    var displayID: UInt32
    /// Global Cocoa coordinates (bottom-left origin of the primary screen).
    var frame: CGRect
    var visibleFrame: CGRect
    var safeAreaTop: CGFloat
    var auxiliaryTopLeft: CGRect?
    var auxiliaryTopRight: CGRect?
    var scale: CGFloat

    @MainActor init(_ screen: NSScreen) {
        name = screen.localizedName
        displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
        frame = screen.frame
        visibleFrame = screen.visibleFrame
        safeAreaTop = screen.safeAreaInsets.top
        auxiliaryTopLeft = screen.auxiliaryTopLeftArea
        auxiliaryTopRight = screen.auxiliaryTopRightArea
        scale = screen.backingScaleFactor
    }

    init(name: String, displayID: UInt32 = 1, frame: CGRect, visibleFrame: CGRect, safeAreaTop: CGFloat = 0,
         auxiliaryTopLeft: CGRect? = nil, auxiliaryTopRight: CGRect? = nil, scale: CGFloat = 2) {
        self.name = name
        self.displayID = displayID
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.safeAreaTop = safeAreaTop
        self.auxiliaryTopLeft = auxiliaryTopLeft
        self.auxiliaryTopRight = auxiliaryTopRight
        self.scale = scale
    }

    /// Height of the menu bar strip when it is showing (0 when hidden).
    var menuBarHeight: CGFloat { max(0, frame.maxY - visibleFrame.maxY) }
}

/// Where and how big the island is on one screen. Coordinates inside the
/// panel are SwiftUI's: top-left origin.
struct IslandLayout: Equatable, Sendable {
    enum Style: String, Sendable { case notch, capsule }

    var style: Style
    /// Notch size in points; zero for the capsule.
    var notchWidth: CGFloat
    var notchHeight: CGFloat
    /// Distance from the panel's top edge to the island's top edge.
    var topInset: CGFloat
    /// The panel never changes size; the island animates inside it.
    var panelSize: CGSize

    static let sidePadding: CGFloat = 16
    /// Room kept free on each side of the notch.
    static let notchMargin: CGFloat = 50
    static let capsuleWidth: CGFloat = 360
    static let capsuleTop: CGFloat = 12
    static let capsuleRadius: CGFloat = 22
    static let notchRadius: CGFloat = 26
    /// Transparent margin around the island for its shadow.
    static let shadowPad: CGFloat = 48
    static let maxHeight: CGFloat = 460

    var isNotch: Bool { style == .notch }

    func width(for state: IslandState) -> CGFloat {
        switch style {
        case .notch: max(notchWidth + 2 * Self.notchMargin, state.designWidth)
        case .capsule: state == .idle ? Self.capsuleWidth : state.designWidth
        }
    }

    /// Height of the top row. With a notch it equals the notch height so the
    /// row sits beside the notch; the idle island is only this row.
    func headerHeight(for state: IslandState) -> CGFloat {
        switch style {
        case .notch: notchHeight
        case .capsule: 44
        }
    }

    /// Free width on each side of the notch for header content.
    func sideWidth(for state: IslandState) -> CGFloat {
        guard isNotch else { return width(for: state) - 2 * Self.sidePadding }
        return max(0, (width(for: state) - notchWidth) / 2 - Self.sidePadding - 6)
    }

    /// Synthetic layout for a notched MacBook screen (used when rendering
    /// without a notched display attached).
    static let syntheticNotch = ScreenMetrics(
        name: "Synthetic notched 1728x1117", frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
        visibleFrame: CGRect(x: 0, y: 0, width: 1728, height: 1085), safeAreaTop: 32,
        auxiliaryTopLeft: CGRect(x: 0, y: 1085, width: 771.5, height: 32),
        auxiliaryTopRight: CGRect(x: 956.5, y: 1085, width: 771.5, height: 32))

    static let syntheticExternal = ScreenMetrics(
        name: "Synthetic external 2560x1440", frame: CGRect(x: 1728, y: 0, width: 2560, height: 1440),
        visibleFrame: CGRect(x: 1728, y: 0, width: 2560, height: 1415), scale: 1)
}

enum Placement {
    /// The notch in global Cocoa coordinates, or nil for a screen without one.
    /// `auxiliaryTopLeftArea`/`RightArea` are taken as global when they lie
    /// inside the screen frame, else as relative to the screen's origin.
    static func notchRect(_ m: ScreenMetrics) -> CGRect? {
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

    static func layout(for m: ScreenMetrics) -> IslandLayout {
        let maxStateWidth = IslandState.allCases.map(\.designWidth).max() ?? 520
        let height = min(IslandLayout.maxHeight, (m.frame.height * 0.6).rounded(.down))
        if let n = notchRect(m) {
            let w = max(maxStateWidth, n.width + 2 * IslandLayout.notchMargin)
            return IslandLayout(style: .notch, notchWidth: n.width, notchHeight: n.height, topInset: 0,
                                panelSize: CGSize(width: w + 2 * IslandLayout.shadowPad, height: height + IslandLayout.shadowPad))
        }
        let top = m.menuBarHeight + IslandLayout.capsuleTop
        return IslandLayout(style: .capsule, notchWidth: 0, notchHeight: 0, topInset: top,
                            panelSize: CGSize(width: maxStateWidth + 2 * IslandLayout.shadowPad,
                                              height: top + height + IslandLayout.shadowPad))
    }

    /// Horizontal centre of the island: the notch centre, or the screen centre.
    static func centerX(_ m: ScreenMetrics) -> CGFloat {
        notchRect(m)?.midX ?? m.frame.midX
    }

    /// Panel frame in global Cocoa coordinates: top edge on the screen's top edge.
    static func panelFrame(_ m: ScreenMetrics, _ l: IslandLayout) -> CGRect {
        var x = (centerX(m) - l.panelSize.width / 2).rounded()
        x = min(max(x, m.frame.minX), m.frame.maxX - l.panelSize.width)
        return CGRect(x: x, y: m.frame.maxY - l.panelSize.height, width: l.panelSize.width, height: l.panelSize.height)
    }

    /// Island frame for a state of the given content height, global Cocoa coordinates.
    static func islandFrame(_ m: ScreenMetrics, _ l: IslandLayout, state: IslandState, height: CGFloat) -> CGRect {
        let panel = panelFrame(m, l)
        let w = l.width(for: state)
        return CGRect(x: panel.midX - w / 2, y: m.frame.maxY - l.topInset - height, width: w, height: height)
    }

    /// Cocoa global rect → Quartz global rect (top-left origin of the primary display).
    static func quartz(_ r: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    /// Island outline: flat top with rounded bottom corners under a notch,
    /// a capsule otherwise. `rect` is in any y-up or y-down space; only the
    /// corner radii matter for hit testing.
    static func cornerRadius(_ l: IslandLayout, height: CGFloat) -> CGFloat {
        l.isNotch ? min(IslandLayout.notchRadius, height / 2) : min(IslandLayout.capsuleRadius, height / 2)
    }

    /// Whether a point (global Cocoa) is inside the visible island shape.
    /// Under a notch the top corners are square, the bottom ones rounded.
    static func hit(_ p: CGPoint, island r: CGRect, layout l: IslandLayout, slop: CGFloat = 2) -> Bool {
        let rect = r.insetBy(dx: -slop, dy: -slop)
        guard rect.contains(p) else { return false }
        let radius = cornerRadius(l, height: r.height)
        let path = CGMutablePath()
        if l.isNotch {
            // Cocoa y-up: bottom corners are at minY.
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.minX, y: rect.minY), radius: radius)
            path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.minX, y: rect.maxY), radius: radius)
            path.closeSubpath()
        } else {
            path.addRoundedRect(in: rect, cornerWidth: radius, cornerHeight: radius)
        }
        return path.contains(p)
    }
}
