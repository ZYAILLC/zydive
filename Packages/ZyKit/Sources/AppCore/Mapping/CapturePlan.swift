// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// What the screen capturer may show the model. Pure, so the privacy rule is
/// testable: when the user shares one app, the rest of the display is never
/// captured.
public enum CaptureSource: String, Hashable, Sendable {
    /// The whole display (minus this app's own windows).
    case display
    /// Only the shared app's windows, at their screen positions.
    case targetApp = "target-app"
    /// Capture nothing.
    case refuse

    /// Sharing a display captures it; sharing an app captures only that app
    /// and fails closed: when the app has no capturable window, nothing.
    public static func choose(scope: ShareScope, appCapturable: Bool) -> CaptureSource {
        switch scope {
        case .display: .display
        case .app: appCapturable ? .targetApp : .refuse
        }
    }

    /// Frames are masked to the app's windows, cropped, and bound to its
    /// process instance (app sharing only).
    public static func guardsFrames(_ scope: ShareScope) -> Bool {
        if case .app = scope { return true }
        return false
    }

    /// Takeover refuses clicks that would land on another app's window (app
    /// sharing only; with a whole display shared the agent may act anywhere).
    public static func restrictsClicks(_ scope: ShareScope) -> Bool { guardsFrames(scope) }

    /// One window as ScreenCaptureKit lists it.
    public struct Window: Hashable, Sendable {
        public var pid: Int32
        public var onScreen: Bool
        public var layer: Int

        public init(pid: Int32, onScreen: Bool, layer: Int) {
            self.pid = pid
            self.onScreen = onScreen
            self.layer = layer
        }
    }

    /// The app is capturable only when its exact process (by pid, so a second
    /// instance of the same app does not count) has a normal window on screen.
    public static func capturable(pid: Int32, windows: [Window]) -> Bool {
        windows.contains { $0.pid == pid && $0.onScreen && $0.layer == 0 }
    }

    /// Frames stay bound to the process they started with: nil `current`
    /// (exited) or another process under the same pid (different start time)
    /// stops them.
    public static func stillBound(_ bound: TargetProcess, current: TargetProcess?) -> Bool {
        guard let current else { return false }
        return current.pid == bound.pid && current.startedAt == bound.startedAt
    }

    /// A window rectangle in Quartz global points.
    public struct Rect: Hashable, Sendable {
        public var x, y, w, h: Double

        public init(x: Double, y: Double, w: Double, h: Double) {
            self.x = x
            self.y = y
            self.w = w
            self.h = h
        }
    }

    /// The crop around the app's windows: their bounding box grown by `pad`
    /// points, rounded outward and clipped to the display. Nil without a
    /// window on this display. The result is a display-like geometry, so
    /// `Mapping` maps it unchanged. Windows under 8 points are ignored.
    public static func cropRegion(windows: [Rect], display d: DisplayGeometry, pad: Double = 8) -> DisplayGeometry? {
        var x0 = Double.infinity, y0 = Double.infinity, x1 = -Double.infinity, y1 = -Double.infinity
        for r in windows where r.w >= 8 && r.h >= 8 {
            x0 = min(x0, r.x)
            y0 = min(y0, r.y)
            x1 = max(x1, r.x + r.w)
            y1 = max(y1, r.y + r.h)
        }
        guard x1 > x0, y1 > y0 else { return nil }
        let cx0 = max(d.x, (x0 - pad).rounded(.down)), cy0 = max(d.y, (y0 - pad).rounded(.down))
        let cx1 = min(d.x + d.widthPt, (x1 + pad).rounded(.up)), cy1 = min(d.y + d.heightPt, (y1 + pad).rounded(.up))
        guard cx1 - cx0 >= 16, cy1 - cy0 >= 16 else { return nil }
        return DisplayGeometry(id: d.id, x: cx0, y: cy0, widthPt: cx1 - cx0, heightPt: cy1 - cy0, scale: d.scale)
    }

    /// Frame-pixel rectangles of the app's windows, clipped to the frame.
    /// Everything outside them is blacked out before a frame is used,
    /// whatever the capture filter returned. Windows on other displays are
    /// dropped.
    public static func maskRects(windows: [Rect], mapping m: Mapping) -> [PixelRect] {
        let d = m.display
        var out: [PixelRect] = []
        for r in windows {
            let x0 = max(r.x, d.x), y0 = max(r.y, d.y)
            let x1 = min(r.x + r.w, d.x + d.widthPt), y1 = min(r.y + r.h, d.y + d.heightPt)
            guard x1 > x0, y1 > y0 else { continue }
            let sx = Double(m.shotW) / d.widthPt, sy = Double(m.shotH) / d.heightPt
            let px = Int(((x0 - d.x) * sx).rounded(.down)), py = Int(((y0 - d.y) * sy).rounded(.down))
            let pw = min(m.shotW - px, Int(((x1 - x0) * sx).rounded(.up)))
            let ph = min(m.shotH - py, Int(((y1 - y0) * sy).rounded(.up)))
            if pw > 0, ph > 0 { out.append(PixelRect(x: px, y: py, width: pw, height: ph)) }
        }
        return out
    }

    /// The first point where `planned` would press, release or scroll that is
    /// not on the app's own frontmost window, and the window that would take
    /// the event instead (another app's window on top, or nil for a point no
    /// window covers). `stack` is every on-screen window, front to back. A
    /// press without a point (`hold mouse`) acts at `pointer`; a release
    /// without a point is never refused, so a held button can always be let
    /// go. Nil when every point is on the app.
    public static func offTarget(_ planned: [OSEvent], stack: [StackedWindow], pointer: (x: Double, y: Double))
        -> (point: (x: Double, y: Double), blocker: StackedWindow?)?
    {
        for e in planned {
            let p: (x: Double, y: Double)
            switch e.kind {
            case .mouseDown, .mouseUp, .scroll:
                if let x = e.x, let y = e.y {
                    p = (x, y)
                } else if e.kind == .mouseDown {
                    p = pointer
                } else {
                    continue
                }
            default:
                continue
            }
            let top = stack.first { $0.contains(p.x, p.y) }
            if top?.isTarget != true { return (p, top) }
        }
        return nil
    }

    /// `offTarget` with only the app's windows known (all treated as on top).
    public static func offWindow(_ planned: [OSEvent], windows: [Rect], pointer: (x: Double, y: Double))
        -> (x: Double, y: Double)?
    {
        let stack = windows.map { StackedWindow(x: $0.x, y: $0.y, w: $0.w, h: $0.h, isTarget: true) }
        return offTarget(planned, stack: stack, pointer: pointer)?.point
    }
}

/// One on-screen window (Quartz global points), whether the target app owns
/// it, and its owner's name when known.
public struct StackedWindow: Hashable, Sendable {
    public var x, y, w, h: Double
    public var isTarget: Bool
    public var owner: String?

    public init(x: Double, y: Double, w: Double, h: Double, isTarget: Bool, owner: String? = nil) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
        self.isTarget = isTarget
        self.owner = owner
    }

    public func contains(_ px: Double, _ py: Double) -> Bool { px >= x && px < x + w && py >= y && py < y + h }
}
