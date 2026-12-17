// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

// Pure geometry for drawings. Global coordinates are Quartz points: origin at
// the main display's top-left, Y down, secondary displays at their bounds
// origin (may be negative).

/// Where a drawing lands, in global points.
public struct DrawPlacement: Equatable, Sendable {
    /// Bounds of the shape (a box, the circle's square, the path's bounds).
    public var rect: ScreenRect
    /// Line and arrow ends, stroke and ink points (absolute).
    public var points: [ScreenPoint]
    /// Where text, badges and cards attach.
    public var anchor: ScreenPoint

    public init(rect: ScreenRect, points: [ScreenPoint] = [], anchor: ScreenPoint? = nil) {
        self.rect = rect
        self.points = points
        self.anchor = anchor ?? ScreenPoint(x: rect.midX, y: rect.maxY)
    }

    public func offsetBy(dx: Double, dy: Double) -> DrawPlacement {
        DrawPlacement(
            rect: rect.offsetBy(dx: dx, dy: dy), points: points.map { ScreenPoint(x: $0.x + dx, y: $0.y + dy) },
            anchor: ScreenPoint(x: anchor.x + dx, y: anchor.y + dy))
    }
}

public enum DrawGeometry {
    /// Where `d` lands. `mapping`: the frame the line was written for.
    /// `element`: the element's frame now (global points) for `#N` drawings.
    /// `bounds`: the display the drawing is on (arrows to an element start inside it).
    public static func place(
        _ d: DrawCommand, mapping: Mapping?, element: ScreenRect? = nil, bounds: ScreenRect? = nil
    ) -> DrawPlacement? {
        if d.element != nil {
            guard let element else { return nil }
            return placeOnElement(d, element, bounds: bounds)
        }
        if d.shape == .answer && d.x == nil { return nil }  // the overlay picks the place
        guard let m = mapping else { return nil }
        func g(_ x: Int, _ y: Int) -> ScreenPoint {
            let p = m.toGlobal(Double(x), Double(y))
            return ScreenPoint(x: p.x, y: p.y)
        }
        func len(_ dx: Int, _ dy: Int) -> ScreenSize {
            let s = m.scaleDelta(Double(dx), Double(dy))
            return ScreenSize(width: s.0, height: s.1)
        }
        switch d.shape {
        case .box, .highlight, .ellipse, .erase:
            guard let x = d.x, let y = d.y, let w = d.width, let h = d.height else { return nil }
            let a = g(x, y), s = len(w, h)
            // toGlobal maps a pixel to its centre; the box starts at its corner.
            let half = len(1, 1)
            return DrawPlacement(
                rect: ScreenRect(x: a.x - half.width / 2, y: a.y - half.height / 2, width: s.width, height: s.height))
        case .circle:
            guard let x = d.x, let y = d.y, let radius = d.radius else { return nil }
            let c = g(x, y), r = Double(radius) * m.display.widthPt / Double(m.shotW)
            return DrawPlacement(rect: ScreenRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        case .line, .arrow:
            guard let x1 = d.x1, let y1 = d.y1, let x2 = d.x2, let y2 = d.y2 else { return nil }
            let a = g(x1, y1), b = g(x2, y2)
            return DrawPlacement(rect: bounding([a, b]), points: [a, b], anchor: a)
        case .stroke:
            guard let pts = d.points, pts.count >= 2 else { return nil }
            let points = pts.map { g($0.x, $0.y) }
            return DrawPlacement(rect: bounding(points), points: points)
        case .pen, .marker:
            guard var x = d.x, var y = d.y, let moves = d.moves, !moves.isEmpty else { return nil }
            var points = [g(x, y)]
            for mv in moves {
                x += mv.x
                y += mv.y
                points.append(g(x, y))
            }
            return DrawPlacement(rect: bounding(points), points: points)
        case .step, .label, .card, .text, .answer:
            guard let x = d.x, let y = d.y else { return nil }
            let p = g(x, y)
            return DrawPlacement(rect: ScreenRect(x: p.x - 13, y: p.y - 13, width: 26, height: 26), anchor: p)
        }
    }

    static func placeOnElement(_ d: DrawCommand, _ el: ScreenRect, bounds: ScreenRect?) -> DrawPlacement? {
        let c = ScreenPoint(x: el.midX, y: el.midY)
        switch d.shape {
        case .box, .highlight:
            return DrawPlacement(rect: el.insetBy(dx: -4, dy: -4))
        case .ellipse:
            return DrawPlacement(rect: el.insetBy(dx: -10, dy: -8))
        case .circle:
            let r = hypot(el.width, el.height) / 2 + 4
            return DrawPlacement(rect: ScreenRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        case .arrow:
            let (a, b) = arrowToElement(el, bounds: bounds)
            return DrawPlacement(rect: bounding([a, b]), points: [a, b], anchor: a)
        case .step:
            // Pinned to the element's left edge, like a margin number.
            let p = ScreenPoint(x: el.minX - 4, y: el.midY)
            return DrawPlacement(rect: ScreenRect(x: p.x - 13, y: p.y - 13, width: 26, height: 26), anchor: p)
        case .label:
            return DrawPlacement(rect: el, anchor: ScreenPoint(x: el.midX, y: el.maxY + 6))
        case .card, .answer:
            return DrawPlacement(rect: el, anchor: ScreenPoint(x: el.maxX + 12, y: el.minY))
        default:
            return nil
        }
    }

    /// An arrow that comes in from outside the element (up-left first, then
    /// the other corners) and stops just short of its edge.
    public static func arrowToElement(_ el: ScreenRect, bounds: ScreenRect?, reach: Double = 90) -> (ScreenPoint, ScreenPoint) {
        let c = ScreenPoint(x: el.midX, y: el.midY)
        let dirs: [(Double, Double)] = [(-1, -1), (1, -1), (-1, 1), (1, 1)]
        var start = ScreenPoint(x: el.minX - reach, y: el.minY - reach * 0.6)
        for (dx, dy) in dirs {
            let s = ScreenPoint(
                x: (dx < 0 ? el.minX : el.maxX) + dx * reach, y: (dy < 0 ? el.minY : el.maxY) + dy * reach * 0.6)
            if bounds.map({ $0.insetBy(dx: 12, dy: 12).contains(s) }) ?? true {
                start = s
                break
            }
        }
        let end = edgePoint(of: el.insetBy(dx: -6, dy: -6), from: start, center: c)
        return (start, end)
    }

    /// Where the segment from `p` to the centre enters `r`.
    public static func edgePoint(of r: ScreenRect, from p: ScreenPoint, center c: ScreenPoint) -> ScreenPoint {
        let dx = p.x - c.x, dy = p.y - c.y
        guard dx != 0 || dy != 0 else { return c }
        let tx = dx == 0 ? Double.infinity : (r.width / 2) / abs(dx)
        let ty = dy == 0 ? Double.infinity : (r.height / 2) / abs(dy)
        let t = min(tx, ty, 1)
        return ScreenPoint(x: c.x + dx * t, y: c.y + dy * t)
    }

    public static func bounding(_ pts: [ScreenPoint]) -> ScreenRect {
        guard let f = pts.first else { return ScreenRect(x: 0, y: 0, width: 0, height: 0) }
        var minX = f.x, minY = f.y, maxX = f.x, maxY = f.y
        for p in pts.dropFirst() {
            minX = min(minX, p.x)
            minY = min(minY, p.y)
            maxX = max(maxX, p.x)
            maxY = max(maxY, p.y)
        }
        return ScreenRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Control point of a curved arrow (quadratic), bending to the side that
    /// points up the screen; nil when straight.
    public static func arrowControl(from a: ScreenPoint, to b: ScreenPoint, straight: Bool = false) -> ScreenPoint? {
        if straight { return nil }
        let dx = b.x - a.x, dy = b.y - a.y
        let d = hypot(dx, dy)
        guard d > 1 else { return nil }
        var n = ScreenPoint(x: -dy / d, y: dx / d)
        if n.y > 0 || (n.y == 0 && n.x > 0) { n = ScreenPoint(x: -n.x, y: -n.y) }
        let bend = min(d * 0.2, 80)
        return ScreenPoint(x: (a.x + b.x) / 2 + n.x * bend, y: (a.y + b.y) / 2 + n.y * bend)
    }

    /// Direction (radians) the arrow head points: along the curve at its end.
    public static func headAngle(from a: ScreenPoint, to b: ScreenPoint, control: ScreenPoint?) -> Double {
        let from = control ?? a
        return atan2(b.y - from.y, b.x - from.x)
    }

    /// The two back corners of an arrow head at `tip`.
    public static func headCorners(tip: ScreenPoint, angle: Double, size: Double = 14) -> (ScreenPoint, ScreenPoint) {
        let spread = Double.pi / 7
        return (
            ScreenPoint(x: tip.x - cos(angle - spread) * size, y: tip.y - sin(angle - spread) * size),
            ScreenPoint(x: tip.x - cos(angle + spread) * size, y: tip.y - sin(angle + spread) * size)
        )
    }
}

/// Catmull-Rom smoothing: a cubic Bezier per segment through every point.
public enum Smooth {
    public struct Segment: Equatable, Sendable {
        public var c1: ScreenPoint
        public var c2: ScreenPoint
        public var end: ScreenPoint
    }

    public static func segments(_ pts: [ScreenPoint]) -> [Segment] {
        guard pts.count >= 2 else { return [] }
        var out: [Segment] = []
        for i in 0..<(pts.count - 1) {
            let p0 = pts[max(0, i - 1)], p1 = pts[i], p2 = pts[i + 1], p3 = pts[min(pts.count - 1, i + 2)]
            let c1 = ScreenPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
            let c2 = ScreenPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
            out.append(Segment(c1: c1, c2: c2, end: p2))
        }
        return out
    }
}

/// A polyline walked by length: ink pacing and the pointer following the pen.
public enum Polyline {
    public static func length(_ pts: [ScreenPoint]) -> Double {
        zip(pts, pts.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
    }

    /// The point `fraction` (0...1) of the way along.
    public static func point(_ pts: [ScreenPoint], at fraction: Double) -> ScreenPoint? {
        guard let first = pts.first else { return nil }
        let total = length(pts)
        guard total > 0 else { return first }
        var left = min(max(fraction, 0), 1) * total
        for (a, b) in zip(pts, pts.dropFirst()) {
            let d = hypot(b.x - a.x, b.y - a.y)
            if left <= d {
                let k = d == 0 ? 0 : left / d
                return ScreenPoint(x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k)
            }
            left -= d
        }
        return pts.last
    }

    /// How long ink takes to draw at `speed` points per second (0.2-6 s).
    public static func duration(_ pts: [ScreenPoint], speed: Double) -> Double {
        min(max(length(pts) / max(speed, 1), 0.2), 6)
    }
}

/// Colours by name or #RRGGBB[AA], as sRGB components 0...1.
public enum DrawColor {
    public typealias RGBA = (r: Double, g: Double, b: Double, a: Double)

    public static let names: [String: UInt32] = [
        "red": 0xFF3B30, "orange": 0xFF9500, "yellow": 0xFFCC00, "green": 0x34C759, "mint": 0x00C7BE,
        "teal": 0x30B0C7, "cyan": 0x32ADE6, "blue": 0x007AFF, "indigo": 0x5856D6, "purple": 0xAF52DE,
        "pink": 0xFF2D55, "brown": 0xA2845E, "gray": 0x8E8E93, "white": 0xFFFFFF, "black": 0x000000,
    ]

    /// The overlay's own colours: shapes without a colour, accents, cards.
    public static let primary: UInt32 = 0x1F66E5
    public static let accent: UInt32 = 0xFFB938
    public static let card: UInt32 = 0x0A0D12

    /// Lowest alpha a drawing may have (`#RRGGBBAA`), as the parser enforces it.
    public static let minAlpha = DrawLines.minAlpha

    public static func rgba(_ s: String?) -> RGBA? {
        guard let s = s?.lowercased() else { return nil }
        if let v = names[s] { return components(v, a: 1) }
        let hex = s.dropFirst()
        guard s.hasPrefix("#"), hex.count == 6 || hex.count == 8, hex.allSatisfy(\.isHexDigit),
            let v = UInt64(hex, radix: 16)
        else { return nil }
        if hex.count == 6 { return components(UInt32(v), a: 1) }
        // Never fainter than the parser's floor, whatever reached the overlay.
        return components(UInt32(v >> 8), a: Double(max(Int(v & 0xFF), minAlpha)) / 255)
    }

    public static func components(_ v: UInt32, a: Double) -> RGBA {
        (Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255, a)
    }
}

// MARK: - Displays: one overlay panel per display

public enum OverlayGeometry {
    /// AppKit frame (bottom-left origin of the main display) of a display
    /// given in Quartz global points: the frame its overlay panel takes.
    public static func appKitFrame(of d: DisplayGeometry, mainHeight: Double) -> ScreenRect {
        ScreenRect(x: d.x, y: mainHeight - (d.y + d.heightPt), width: d.widthPt, height: d.heightPt)
    }

    /// A global point in display `d`'s panel (top-left origin, points).
    public static func local(_ p: ScreenPoint, in d: DisplayGeometry) -> ScreenPoint {
        ScreenPoint(x: p.x - d.x, y: p.y - d.y)
    }

    public static func frame(of d: DisplayGeometry) -> ScreenRect {
        ScreenRect(x: d.x, y: d.y, width: d.widthPt, height: d.heightPt)
    }

    /// Displays a drawing touches (each panel draws it, clipped to itself).
    public static func displays(touching r: ScreenRect, in ds: [DisplayGeometry]) -> [DisplayGeometry] {
        ds.filter { frame(of: $0).intersects(r.insetBy(dx: -1, dy: -1)) }
    }

    /// The display holding `p` (else the nearest one).
    public static func display(for p: ScreenPoint, in ds: [DisplayGeometry]) -> DisplayGeometry? {
        ds.first { $0.contains(p.x, p.y) } ?? ds.min { distance(p, frame(of: $0)) < distance(p, frame(of: $1)) }
    }

    static func distance(_ p: ScreenPoint, _ r: ScreenRect) -> Double {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX), dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return hypot(dx, dy)
    }

    /// Snaps a coordinate to the display's pixel grid (crisp lines on Retina).
    public static func pixelAligned(_ v: Double, scale: Double) -> Double {
        guard scale > 0 else { return v }
        return (v * scale).rounded() / scale
    }

    /// Keeps a `size` box near `anchor` inside `bounds` (16 pt margin, below
    /// the menu bar): to the right of the anchor, else left, else below; then
    /// clamped. Without an anchor: the top-right corner.
    public static func placeCard(
        size: ScreenSize, near anchor: ScreenRect?, in bounds: ScreenRect, margin: Double = 16, topInset: Double = 40
    ) -> ScreenRect {
        let area = ScreenRect(
            x: bounds.minX + margin, y: bounds.minY + topInset, width: bounds.width - 2 * margin,
            height: bounds.height - topInset - margin)
        var r: ScreenRect
        if let a = anchor {
            let right = ScreenRect(x: a.maxX + 14, y: a.minY, width: size.width, height: size.height)
            let left = ScreenRect(x: a.minX - 14 - size.width, y: a.minY, width: size.width, height: size.height)
            let below = ScreenRect(x: a.minX, y: a.maxY + 14, width: size.width, height: size.height)
            r =
                [right, left, below].first {
                    area.contains(ScreenPoint(x: $0.minX, y: $0.minY)) && area.contains(ScreenPoint(x: $0.maxX, y: $0.minY))
                } ?? right
        } else {
            r = ScreenRect(x: area.maxX - size.width, y: area.minY, width: size.width, height: size.height)
        }
        r.x = min(max(r.minX, area.minX), area.maxX - size.width)
        r.y = min(max(r.minY, area.minY), max(area.minY, area.maxY - size.height))
        return r
    }
}

// MARK: - Capture: which of our own windows the model sees

/// What the full-display capture filter does with this app's own windows.
public enum OwnWindowFilter: Equatable, Sendable {
    /// Leave out this app, except these windows (the drawing layer).
    case excludeApp(except: [UInt32])
    /// Show this app's windows, except these.
    case excludeWindows([UInt32])

    /// `includeOwn`: the model may see this app's other windows.
    /// `drawVisible`: the model sees its own drawings (only while explaining).
    public static func choose(includeOwn: Bool, drawVisible: Bool, drawWindows: [UInt32]) -> OwnWindowFilter {
        switch (includeOwn, drawVisible) {
        case (false, true): .excludeApp(except: drawWindows)
        case (false, false): .excludeApp(except: [])
        case (true, true): .excludeWindows([])
        case (true, false): .excludeWindows(drawWindows)
        }
    }

    /// True when a window with this id ends up in the frames.
    public func shows(_ id: UInt32, isOurs: Bool) -> Bool {
        switch self {
        case .excludeApp(let except): !isOurs || except.contains(id)
        case .excludeWindows(let ids): !ids.contains(id)
        }
    }
}
