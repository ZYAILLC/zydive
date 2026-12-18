// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import AppKit
import CoreText

// Colours, sizes and fonts of the drawing layer, shared by the renderer and
// the layout code so what is measured is what is drawn.

extension CGRect {
    init(_ r: ScreenRect) { self.init(x: r.minX, y: r.minY, width: r.maxX - r.minX, height: r.maxY - r.minY) }
}

extension ScreenRect {
    init(_ r: CGRect) { self.init(x: r.minX, y: r.minY, width: r.width, height: r.height) }
}

extension CGPoint {
    init(_ p: ScreenPoint) { self.init(x: p.x, y: p.y) }
}

extension ScreenPoint {
    init(_ p: CGPoint) { self.init(x: p.x, y: p.y) }
}

/// The drawing layer's look: the design's colours (primary #1F66E5, accent
/// #FFB938, cards #0A0D12) and sizes.
public enum DrawStyle {
    // MARK: colours

    static func cg(_ v: UInt32, alpha: Double = 1) -> CGColor {
        let c = DrawColor.components(v, a: alpha)
        return CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a)
    }

    static func cg(_ c: DrawColor.RGBA) -> CGColor { CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a) }

    /// Text on cards.
    static let cardText: UInt32 = 0xF4F6F9
    /// Secondary text on cards (the header).
    static let cardSecondary: UInt32 = 0xB4BDC9
    /// Code blocks on the answer card.
    static let codeBackground: UInt32 = 0x1B2330

    /// The colour a drawing is painted in: the one the model gave, else the
    /// accent for arrows and the highlighter (as the design draws them), else
    /// the primary colour.
    public static func rgba(for d: DrawCommand) -> DrawColor.RGBA {
        if let c = DrawColor.rgba(d.color) { return c }
        switch d.shape {
        case .arrow, .marker: return DrawColor.components(DrawColor.accent, a: 1)
        default: return DrawColor.components(DrawColor.primary, a: 1)
        }
    }

    /// Stroke width in points: the model's `width=N`, else the shape's own.
    public static func lineWidth(for d: DrawCommand) -> CGFloat {
        if let w = d.lineWidth { return CGFloat(min(max(w, 1), 24)) }
        switch d.shape {
        case .marker: return 16
        case .arrow: return 4
        case .stroke, .pen: return 3.5
        default: return 3
        }
    }

    /// The highlighter's ink opacity.
    static let markerAlpha = 0.38
    /// Fill inside a box (and a stronger one inside `highlight`).
    static let boxFillAlpha = 0.08
    static let highlightFillAlpha = 0.18

    // MARK: sizes

    /// Step badge diameter and its white ring.
    public static let badge: CGFloat = 34
    static let badgeRing: CGFloat = 2
    /// Corner radius of a box (smaller boxes get rounder ends instead).
    static let boxCorner: CGFloat = 14
    /// The brand mark that starts every label and text, so no drawn word
    /// passes for the system's or another app's; its width with the gap after it.
    static let mark: CGFloat = 14
    static let markSpan: CGFloat = 18
    /// Cards: width limits, padding, corner, the header line.
    static let cardMinWidth: CGFloat = 140
    static let cardMaxWidth: CGFloat = 280
    static let cardPadH: CGFloat = 15
    static let cardPadV: CGFloat = 13
    static let cardCorner: CGFloat = 14
    static let cardHeader: CGFloat = 20
    static let answerWidth: CGFloat = 380
    static let answerMaxHeight: CGFloat = 420
    /// The indicator pointer: the light mark's size, tip at the target.
    public static let pointerSize: CGFloat = 26

    // MARK: fonts (CTFont; built on use, NSFont is not Sendable)

    static var labelFont: CTFont { NSFont.systemFont(ofSize: 12.5, weight: .semibold) as CTFont }
    static var textFont: CTFont { NSFont.systemFont(ofSize: 15, weight: .semibold) as CTFont }
    static var badgeFont: CTFont { NSFont.systemFont(ofSize: 16, weight: .bold) as CTFont }
    static var cardHeaderFont: CTFont { NSFont.systemFont(ofSize: 11, weight: .semibold) as CTFont }
    static var cardFont: CTFont { NSFont.systemFont(ofSize: 13, weight: .regular) as CTFont }
    static var cardBoldFont: CTFont { NSFont.systemFont(ofSize: 13, weight: .semibold) as CTFont }
    static var headingFont: CTFont { NSFont.systemFont(ofSize: 14.5, weight: .semibold) as CTFont }
    static var codeFont: CTFont { NSFont.monospacedSystemFont(ofSize: 12, weight: .regular) as CTFont }

    // MARK: text

    static func attributed(_ s: String, font: CTFont, color: CGColor) -> NSAttributedString {
        NSAttributedString(
            string: s,
            attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            ])
    }

    /// Size of `text` wrapped at `width`.
    static func size(_ text: NSAttributedString, width: CGFloat = 10_000) -> CGSize {
        guard text.length > 0 else { return .zero }
        let setter = CTFramesetterCreateWithAttributedString(text)
        let s = CTFramesetterSuggestFrameSizeWithConstraints(
            setter, CFRange(location: 0, length: 0), nil, CGSize(width: width, height: 10_000), nil)
        return CGSize(width: ceil(s.width), height: ceil(s.height))
    }

    static func size(_ s: String, font: CTFont, width: CGFloat = 10_000) -> CGSize {
        size(attributed(s, font: font, color: CGColor(gray: 0, alpha: 1)), width: width)
    }
}
