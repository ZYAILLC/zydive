// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import AppKit
import CoreText

/// Everything one display's panel shows at one moment.
public struct DrawScene: Sendable {
    public var items: [DrawItem]
    public var pointer: DrawPointer?
    public var time: Double
    /// The display, in global points.
    public var bounds: CGRect
    public var reduceMotion: Bool

    public init(items: [DrawItem], pointer: DrawPointer? = nil, time: Double, bounds: CGRect, reduceMotion: Bool = false) {
        self.items = items
        self.pointer = pointer
        self.time = time
        self.bounds = bounds
        self.reduceMotion = reduceMotion
    }
}

/// Draws a scene with Core Graphics. Pure: the live panel and the offscreen
/// tests render the same pixels. `ctx` must have its origin at the display's
/// top-left with Y down, one unit per point (scale it for Retina).
public enum DrawRenderer {
    public static func render(_ scene: DrawScene, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: -scene.bounds.minX, y: -scene.bounds.minY)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for item in scene.items where !DrawLayout.isCard(item) {
            draw(item, scene: scene, in: ctx)
        }
        for item in scene.items where DrawLayout.isCard(item) {
            card(item, scene: scene, in: ctx)
        }
        if let p = scene.pointer { pointer(p, scene: scene, in: ctx) }
    }

    // MARK: shapes

    static func draw(_ item: DrawItem, scene: DrawScene, in ctx: CGContext) {
        let alpha = item.opacity(at: scene.time)
        guard alpha > 0.001 else { return }
        let k = item.progress(at: scene.time, reduceMotion: scene.reduceMotion)
        let rgba = DrawStyle.rgba(for: item.command)
        let color = DrawStyle.cg(rgba)
        let w = DrawStyle.lineWidth(for: item.command)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setAlpha(alpha)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        defer { ctx.endTransparencyLayer() }
        let d = item.command
        switch d.shape {
        case .step:
            badge(item, progress: k, reduce: scene.reduceMotion, color: color, bounds: scene.bounds, in: ctx)
        case .label:
            pill(d.text ?? "", at: CGPoint(item.place.anchor), color: color, in: ctx)
        case .text:
            text(d.text ?? "", at: CGPoint(item.place.anchor), color: color, in: ctx)
        case .erase, .card, .answer:
            break
        default:
            guard let full = outline(item), full.count >= 2 else { break }
            let closed = [.box, .highlight, .circle, .ellipse].contains(d.shape)
            let pts = k < 1 ? trim(full, to: k) : full
            if d.shape == .box || d.shape == .highlight, k >= 1 {
                let fill = d.shape == .highlight ? DrawStyle.highlightFillAlpha : DrawStyle.boxFillAlpha
                ctx.addPath(roundedRect(CGRect(item.place.rect)))
                ctx.setFillColor(DrawStyle.cg((rgba.r, rgba.g, rgba.b, rgba.a * fill)))
                ctx.fillPath()
            }
            if d.shape == .marker {
                strokePolyline(pts, closed: false, width: w, color: DrawStyle.cg((rgba.r, rgba.g, rgba.b, DrawStyle.markerAlpha)), in: ctx)
                break
            }
            ink(pts, closed: closed && k >= 1, width: w, rgba: rgba, in: ctx)
            if d.shape == .arrow, k > 0.8, let a = item.place.points.first, let b = item.place.points.last {
                ctx.saveGState()
                ctx.setAlpha(min(1, (k - 0.8) / 0.2))
                head(from: CGPoint(a), to: CGPoint(b), straight: d.straight, width: w, color: color, in: ctx)
                ctx.restoreGState()
            }
        }
        if d.shape != .step, d.shape != .label, let label = d.label, !label.isEmpty, k > 0.6 {
            ctx.saveGState()
            ctx.setAlpha(min(1, (k - 0.6) / 0.4))
            pill(label, at: DrawLayout.labelAnchor(for: item, bounds: scene.bounds), color: color, in: ctx)
            ctx.restoreGState()
        }
    }

    /// The stroked outline of a shape as a polyline (global points), drawn
    /// from where a hand would start; nil for badges, text and cards.
    static func outline(_ item: DrawItem) -> [CGPoint]? {
        let p = item.place
        let r = CGRect(p.rect)
        switch item.command.shape {
        case .box, .highlight:
            return roundedPolyline(r)
        case .circle, .ellipse:
            let c = CGPoint(x: r.midX, y: r.midY), rx = r.width / 2, ry = r.height / 2
            let n = 72
            return (0...n).map { i in
                let a = -Double.pi / 2 + 2 * Double.pi * Double(i) / Double(n)
                return CGPoint(x: c.x + rx * cos(a), y: c.y + ry * sin(a))
            }
        case .line:
            guard let a = p.points.first, let b = p.points.last else { return nil }
            return [CGPoint(a), CGPoint(b)]
        case .arrow:
            guard let a = p.points.first, let b = p.points.last else { return nil }
            guard let c = DrawGeometry.arrowControl(from: a, to: b, straight: item.command.straight) else {
                return [CGPoint(a), CGPoint(b)]
            }
            let n = 32
            return (0...n).map { i in
                let t = Double(i) / Double(n), u = 1 - t
                return CGPoint(x: u * u * a.x + 2 * u * t * c.x + t * t * b.x, y: u * u * a.y + 2 * u * t * c.y + t * t * b.y)
            }
        case .stroke, .pen, .marker:
            guard let first = p.points.first else { return nil }
            var out = [CGPoint(first)]
            var last = first
            for s in Smooth.segments(p.points) {
                for i in 1...8 {
                    let t = Double(i) / 8, u = 1 - t
                    let x = u * u * u * last.x + 3 * u * u * t * s.c1.x + 3 * u * t * t * s.c2.x + t * t * t * s.end.x
                    let y = u * u * u * last.y + 3 * u * u * t * s.c1.y + 3 * u * t * t * s.c2.y + t * t * t * s.end.y
                    out.append(CGPoint(x: x, y: y))
                }
                last = s.end
            }
            return out
        default:
            return nil
        }
    }

    static func cornerRadius(_ r: CGRect) -> CGFloat { min(DrawStyle.boxCorner, min(r.width, r.height) / 3) }

    static func roundedRect(_ r: CGRect) -> CGPath {
        let c = cornerRadius(r)
        return CGPath(roundedRect: r, cornerWidth: c, cornerHeight: c, transform: nil)
    }

    /// A rounded rectangle as a polyline, clockwise from the top-left corner's end.
    static func roundedPolyline(_ r: CGRect) -> [CGPoint] {
        let c = cornerRadius(r)
        var out: [CGPoint] = []
        // Corner centres and their start angles (Y down: clockwise is increasing angle).
        let corners: [(CGPoint, Double)] = [
            (CGPoint(x: r.maxX - c, y: r.minY + c), -Double.pi / 2),
            (CGPoint(x: r.maxX - c, y: r.maxY - c), 0),
            (CGPoint(x: r.minX + c, y: r.maxY - c), Double.pi / 2),
            (CGPoint(x: r.minX + c, y: r.minY + c), Double.pi),
        ]
        out.append(CGPoint(x: r.minX + c, y: r.minY))
        for (centre, start) in corners {
            for i in 0...8 {
                let a = start + Double.pi / 2 * Double(i) / 8
                out.append(CGPoint(x: centre.x + c * cos(a), y: centre.y + c * sin(a)))
            }
        }
        out.append(CGPoint(x: r.minX + c, y: r.minY))
        return out
    }

    /// The first `fraction` of a polyline by length.
    static func trim(_ pts: [CGPoint], to fraction: Double) -> [CGPoint] {
        guard pts.count >= 2, fraction < 1 else { return pts }
        let total = zip(pts, pts.dropFirst()).reduce(0.0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
        var left = max(0, fraction) * total
        var out = [pts[0]]
        for (a, b) in zip(pts, pts.dropFirst()) {
            let d = hypot(b.x - a.x, b.y - a.y)
            if left <= d {
                let k = d == 0 ? 0 : left / d
                out.append(CGPoint(x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k))
                return out
            }
            out.append(b)
            left -= d
        }
        return out
    }

    static func strokePolyline(_ pts: [CGPoint], closed: Bool, width: CGFloat, color: CGColor, in ctx: CGContext) {
        guard pts.count >= 2 else { return }
        ctx.beginPath()
        ctx.addLines(between: pts)
        if closed { ctx.closePath() }
        ctx.setLineWidth(width)
        ctx.setStrokeColor(color)
        ctx.strokePath()
    }

    /// A soft glow, a dark halo for light backgrounds, then the ink.
    static func ink(_ pts: [CGPoint], closed: Bool, width w: CGFloat, rgba: DrawColor.RGBA, in ctx: CGContext) {
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 6, color: DrawStyle.cg((rgba.r, rgba.g, rgba.b, 0.5 * rgba.a)))
        strokePolyline(pts, closed: closed, width: w + 2.5, color: CGColor(gray: 0, alpha: 0.28), in: ctx)
        ctx.restoreGState()
        strokePolyline(pts, closed: closed, width: w, color: DrawStyle.cg(rgba), in: ctx)
    }

    static func head(from a: CGPoint, to b: CGPoint, straight: Bool, width: CGFloat, color: CGColor, in ctx: CGContext) {
        let sa = ScreenPoint(a), sb = ScreenPoint(b)
        let control = DrawGeometry.arrowControl(from: sa, to: sb, straight: straight)
        let angle = DrawGeometry.headAngle(from: sa, to: sb, control: control)
        let (l, r) = DrawGeometry.headCorners(tip: sb, angle: angle, size: 11 + Double(width) * 1.6)
        let tip = CGMutablePath()
        tip.move(to: b)
        tip.addLine(to: CGPoint(l))
        tip.addLine(to: CGPoint(r))
        tip.closeSubpath()
        ctx.addPath(tip)
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.28))
        ctx.setLineWidth(2.5)
        ctx.strokePath()
        ctx.addPath(tip)
        ctx.setFillColor(color)
        ctx.fillPath()
    }

    // MARK: badges, labels and text

    static func badge(_ item: DrawItem, progress k: Double, reduce: Bool, color: CGColor, bounds: CGRect, in ctx: CGContext) {
        let p = CGPoint(item.place.anchor)
        // A small pop: 0.6 -> 1.08 -> 1.
        let s = reduce ? 1 : (k < 0.7 ? 0.6 + 0.48 * k / 0.7 : 1.08 - 0.08 * (k - 0.7) / 0.3)
        let d = DrawStyle.badge * s
        let r = CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 4), blur: 12, color: CGColor(gray: 0.01, alpha: 0.3))
        ctx.setFillColor(color)
        ctx.fillEllipse(in: r)
        ctx.restoreGState()
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
        ctx.setLineWidth(DrawStyle.badgeRing)
        ctx.strokeEllipse(in: r.insetBy(dx: DrawStyle.badgeRing / 2, dy: DrawStyle.badgeRing / 2))
        let font = NSFont.systemFont(ofSize: 16 * s, weight: .bold) as CTFont
        line(DrawStyle.attributed("\(item.command.stepNumber ?? 1)", font: font, color: CGColor(gray: 1, alpha: 1)),
             centeredAt: p, in: ctx)
        if let label = item.command.label, !label.isEmpty, k > 0.5 {
            pill(label, at: DrawLayout.labelAnchor(for: item, bounds: bounds), color: color, in: ctx)
        }
    }

    static func pill(_ s: String, at anchor: CGPoint, color: CGColor, in ctx: CGContext) {
        guard !s.isEmpty else { return }
        let r = DrawLayout.labelRect(s, icon: nil, at: anchor)
        let shape = CGPath(roundedRect: r, cornerWidth: r.height / 2, cornerHeight: r.height / 2, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 4, color: CGColor(gray: 0, alpha: 0.25))
        ctx.addPath(shape)
        ctx.setFillColor(color)
        ctx.fillPath()
        ctx.restoreGState()
        ctx.addPath(shape)
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.85))
        ctx.setLineWidth(1)
        ctx.strokePath()
        mark(centeredAt: CGPoint(x: r.minX + 8 + DrawStyle.mark / 2, y: r.midY), in: ctx)
        line(DrawStyle.attributed(s, font: DrawStyle.labelFont, color: CGColor(gray: 1, alpha: 1)),
             leftAt: CGPoint(x: r.minX + 10 + DrawStyle.markSpan, y: r.midY), in: ctx)
    }

    static func text(_ s: String, at p: CGPoint, color: CGColor, in ctx: CGContext) {
        mark(centeredAt: CGPoint(x: p.x + DrawStyle.mark / 2, y: p.y), ring: color, in: ctx)
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 3, color: CGColor(gray: 0, alpha: 0.55))
        line(DrawStyle.attributed(s, font: DrawStyle.textFont, color: color), leftAt: CGPoint(x: p.x + DrawStyle.markSpan, y: p.y), in: ctx)
        ctx.restoreGState()
    }

    /// The brand mark on a white disc: the same before every drawn word.
    static func mark(centeredAt c: CGPoint, ring: CGColor? = nil, in ctx: CGContext) {
        let d = DrawStyle.mark
        let r = CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fillEllipse(in: r)
        if let ring {
            ctx.setStrokeColor(ring)
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: r.insetBy(dx: 0.75, dy: 0.75))
        }
        let size = d * 0.78
        blade(tip: CGPoint(x: c.x - size * 33 / 74, y: c.y - size * 33 / 74), size: size, in: ctx)
    }

    /// One line of text, vertically centred on `p.y`, starting at `p.x`.
    static func line(_ s: NSAttributedString, leftAt p: CGPoint, in ctx: CGContext) {
        let l = CTLineCreateWithAttributedString(s)
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        _ = CTLineGetTypographicBounds(l, &ascent, &descent, &leading)
        draw(l, baseline: CGPoint(x: p.x, y: p.y + (ascent - descent) / 2), in: ctx)
    }

    static func line(_ s: NSAttributedString, centeredAt p: CGPoint, in ctx: CGContext) {
        let l = CTLineCreateWithAttributedString(s)
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let w = CTLineGetTypographicBounds(l, &ascent, &descent, &leading)
        draw(l, baseline: CGPoint(x: p.x - w / 2, y: p.y + (ascent - descent) / 2), in: ctx)
    }

    /// Core Text draws Y up: flip around the baseline.
    static func draw(_ l: CTLine, baseline p: CGPoint, in ctx: CGContext) {
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.translateBy(x: p.x, y: p.y)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textPosition = .zero
        CTLineDraw(l, ctx)
        ctx.restoreGState()
    }

    /// Wrapped text inside `r` (lines that do not fit are left out).
    static func frame(_ s: NSAttributedString, in r: CGRect, ctx: CGContext) {
        guard s.length > 0, r.width > 0, r.height > 0 else { return }
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.translateBy(x: r.minX, y: r.maxY)
        ctx.scaleBy(x: 1, y: -1)
        let setter = CTFramesetterCreateWithAttributedString(s)
        let f = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), CGPath(rect: CGRect(origin: .zero, size: r.size), transform: nil), nil)
        CTFrameDraw(f, ctx)
        ctx.restoreGState()
    }

    // MARK: cards

    static func card(_ item: DrawItem, scene: DrawScene, in ctx: CGContext) {
        let alpha = item.opacity(at: scene.time)
        guard alpha > 0.001 else { return }
        let k = item.progress(at: scene.time, reduceMotion: scene.reduceMotion)
        let rgba = DrawStyle.rgba(for: item.command)
        let accent = DrawStyle.cg(rgba)
        let r = DrawLayout.cardRect(for: item, bounds: scene.bounds)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setAlpha(alpha)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        defer { ctx.endTransparencyLayer() }
        if !DrawLayout.isFreeAnswer(item) { connector(item, card: r, color: accent, in: ctx) }
        // A short grow-in from the top-left corner (none with Reduce Motion).
        let s = scene.reduceMotion ? 1 : 0.96 + 0.04 * k
        ctx.translateBy(x: r.minX, y: r.minY)
        ctx.scaleBy(x: s, y: s)
        let local = CGRect(origin: .zero, size: r.size)
        let shape = CGPath(roundedRect: local, cornerWidth: DrawStyle.cardCorner, cornerHeight: DrawStyle.cardCorner, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 14), blur: 34, color: CGColor(srgbRed: 3 / 255, green: 10 / 255, blue: 18 / 255, alpha: 0.4))
        ctx.addPath(shape)
        ctx.setFillColor(DrawStyle.cg(DrawColor.card, alpha: 0.97))
        ctx.fillPath()
        ctx.restoreGState()
        ctx.addPath(shape)
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.1))
        ctx.setLineWidth(1)
        ctx.strokePath()
        // The accent bar, then the header: the mark and the app's name, so a
        // card never passes for a system alert or another app's window.
        ctx.setFillColor(accent)
        ctx.fill(CGRect(x: 5, y: 10, width: 3, height: local.height - 20))
        let headerY = DrawStyle.cardPadV + DrawStyle.cardHeader / 2 - 3
        blade(tip: CGPoint(x: DrawStyle.cardPadH, y: headerY - 6), size: 13, in: ctx)
        line(DrawStyle.attributed(Brand.appName, font: DrawStyle.cardHeaderFont, color: DrawStyle.cg(DrawStyle.cardSecondary)),
             leftAt: CGPoint(x: DrawStyle.cardPadH + 16, y: headerY), in: ctx)
        let body = CGRect(
            x: DrawStyle.cardPadH, y: DrawStyle.cardPadV + DrawStyle.cardHeader,
            width: local.width - 2 * DrawStyle.cardPadH, height: local.height - DrawStyle.cardHeader - 2 * DrawStyle.cardPadV + 2)
        let text = item.command.text ?? ""
        let attributed =
            item.command.shape == .answer
            ? AnswerText.make(text, accent: accent).text
            : DrawStyle.attributed(text, font: DrawStyle.cardFont, color: DrawStyle.cg(DrawStyle.cardText))
        frame(attributed, in: body, ctx: ctx)
    }

    /// A thin dashed line from a card to what it is about.
    static func connector(_ item: DrawItem, card: CGRect, color: CGColor, in ctx: CGContext) {
        let target = item.onElement ? CGRect(item.place.rect) : CGRect(origin: CGPoint(item.place.anchor), size: .zero)
        let from = DrawGeometry.edgePoint(
            of: ScreenRect(card), from: ScreenPoint(x: target.midX, y: target.midY), center: ScreenPoint(x: card.midX, y: card.midY))
        let to = DrawGeometry.edgePoint(
            of: ScreenRect(target.insetBy(dx: -4, dy: -4)), from: from, center: ScreenPoint(x: target.midX, y: target.midY))
        guard hypot(to.x - from.x, to.y - from.y) > 12 else { return }
        ctx.saveGState()
        ctx.setLineDash(phase: 0, lengths: [4, 4])
        strokePolyline([CGPoint(from), CGPoint(to)], closed: false, width: 1.5, color: color, in: ctx)
        ctx.restoreGState()
        ctx.setFillColor(color)
        ctx.fillEllipse(in: CGRect(x: to.x - 3, y: to.y - 3, width: 6, height: 6))
    }

    // MARK: the pointer

    static func pointer(_ p: DrawPointer, scene: DrawScene, in ctx: CGContext) {
        let alpha = p.opacity(at: scene.time)
        guard alpha > 0.001 else { return }
        let tip = CGPoint(p.tip(at: scene.time, reduceMotion: scene.reduceMotion))
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setAlpha(alpha)
        if let u = p.pulse(at: scene.time, reduceMotion: scene.reduceMotion) {
            let radius = 6 + 18 * u
            ctx.setStrokeColor(DrawStyle.cg(DrawColor.primary, alpha: 1 - u))
            ctx.setLineWidth(2.5)
            ctx.strokeEllipse(in: CGRect(x: tip.x - radius, y: tip.y - radius, width: 2 * radius, height: 2 * radius))
        }
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 4, color: CGColor(gray: 0, alpha: 0.35))
        blade(tip: tip, size: DrawStyle.pointerSize, in: ctx)
        ctx.restoreGState()
        if let label = p.label, p.arrived(at: scene.time, reduceMotion: scene.reduceMotion) {
            let size = DrawLayout.labelRect(label, icon: nil, at: .zero).size
            pill(label, at: CGPoint(x: tip.x + DrawStyle.pointerSize * 0.7 + size.width / 2, y: tip.y + DrawStyle.pointerSize * 0.7),
                 color: DrawStyle.cg(DrawColor.primary), in: ctx)
        }
    }

    /// The logo's light mark (a pointer folded along its middle with light in
    /// the fold), tip at `tip`, `size` points across.
    static func blade(tip: CGPoint, size: CGFloat, in ctx: CGContext) {
        let o = 19.09, k = Double(size) / 74
        func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: tip.x + (x - o) * k, y: tip.y + (y - o) * k) }
        func fill(_ pts: [CGPoint], _ c0: UInt32, _ c1: UInt32, from g0: CGPoint, to g1: CGPoint) {
            ctx.saveGState()
            ctx.beginPath()
            ctx.addLines(between: pts)
            ctx.closePath()
            ctx.clip()
            if let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [DrawStyle.cg(c0), DrawStyle.cg(c1)] as CFArray, locations: [0, 1]) {
                ctx.drawLinearGradient(g, start: g0, end: g1, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
            ctx.restoreGState()
        }
        fill([p(19.09, 19.09), p(85.56, 44.55), p(50.91, 50.91)], 0x4F93FF, 0x1F66E5, from: p(19.09, 19.09), to: p(80.61, 49.50))
        fill([p(19.09, 19.09), p(50.91, 50.91), p(44.55, 85.56)], 0x15489F, 0x0B1F4A, from: p(21.21, 21.21), to: p(50.91, 79.20))
        fill([p(19.09, 19.09), p(43.77, 41.08), p(50.91, 50.91), p(41.08, 43.77)], 0xD6ECFF, 0x8FE6FF, from: p(19.09, 19.09), to: p(50.91, 50.91))
    }
}
