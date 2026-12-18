// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import CoreGraphics
import Foundation

/// Where the parts of a drawing go, in global points (Quartz: top-left of
/// the main display, Y down). The renderer draws exactly these rectangles.
public enum DrawLayout {
    /// A label pill's frame, its top centred under `anchor`.
    static func labelRect(_ text: String, icon: String?, at anchor: CGPoint) -> CGRect {
        let t = DrawStyle.size(text, font: DrawStyle.labelFont, width: 280)
        let w = t.width + 20 + DrawStyle.markSpan, h = max(22, t.height + 8)
        return CGRect(x: anchor.x - w / 2, y: anchor.y, width: w, height: h)
    }

    /// Where a shape's caption goes (the pill's top centre): beside the
    /// shape when the display has room, else under it, else over it. Beside
    /// covers the least of the app: lists and forms run down, not across.
    static func labelAnchor(for item: DrawItem, bounds: CGRect?) -> CGPoint {
        let p = item.place
        let size = labelRect(item.command.label ?? "", icon: nil, at: .zero).size
        switch item.command.shape {
        case .arrow, .line:
            let a = CGPoint(p.points.first ?? p.anchor), b = CGPoint(p.points.last ?? p.anchor)
            // At the tail, away from the head.
            return CGPoint(x: a.x, y: a.y <= b.y ? a.y - size.height - 8 : a.y + 8)
        case .step:
            // Left of the badge (the margin, or outside the window), else right of it.
            let r = DrawStyle.badge / 2 + 6
            let left = CGPoint(x: p.anchor.x - r - size.width / 2, y: p.anchor.y - size.height / 2)
            if bounds.map({ left.x - size.width / 2 >= $0.minX + 8 }) ?? true { return left }
            return CGPoint(x: p.anchor.x + r + size.width / 2, y: p.anchor.y - size.height / 2)
        default:
            let rect = CGRect(p.rect)
            let side = CGPoint(x: rect.maxX + 10 + size.width / 2, y: rect.midY - size.height / 2)
            if bounds.map({ side.x + size.width / 2 <= $0.maxX - 8 }) ?? true { return side }
            let below = CGPoint(x: rect.midX, y: rect.maxY + 8)
            if let b = bounds, below.y + size.height + 8 > b.maxY {
                return CGPoint(x: rect.midX, y: rect.minY - size.height - 8)
            }
            return below
        }
    }

    /// A `text` drawing's frame: the mark, then the words, centred on the anchor's line.
    static func textRect(_ text: String, at anchor: CGPoint) -> CGRect {
        let s = DrawStyle.size(text, font: DrawStyle.textFont)
        return CGRect(x: anchor.x, y: anchor.y - s.height / 2, width: s.width + DrawStyle.markSpan, height: s.height)
    }

    /// A note card's size: the header line, then the text wrapped to the card.
    static func noteSize(_ text: String) -> CGSize {
        let inner = DrawStyle.cardMaxWidth - 2 * DrawStyle.cardPadH
        let t = DrawStyle.size(text, font: DrawStyle.cardFont, width: inner)
        let w = min(DrawStyle.cardMaxWidth, max(DrawStyle.cardMinWidth, t.width + 2 * DrawStyle.cardPadH))
        return CGSize(width: w, height: t.height + DrawStyle.cardHeader + 2 * DrawStyle.cardPadV)
    }

    /// The written answer's size: fixed width, as tall as its blocks (capped).
    static func answerSize(_ text: String) -> CGSize {
        let body = AnswerText.make(text).height(width: DrawStyle.answerWidth - 2 * DrawStyle.cardPadH)
        let h = body + DrawStyle.cardHeader + 2 * DrawStyle.cardPadV
        return CGSize(width: DrawStyle.answerWidth, height: min(DrawStyle.answerMaxHeight, ceil(h)))
    }

    static func isCard(_ item: DrawItem) -> Bool { item.command.shape == .card || item.command.shape == .answer }

    /// An answer with neither coordinates nor an element: the overlay picks its place.
    static func isFreeAnswer(_ item: DrawItem) -> Bool {
        item.command.shape == .answer && item.command.element == nil && item.command.x == nil
    }

    /// Where a card or the answer sits on display `bounds`.
    static func cardRect(for item: DrawItem, bounds: CGRect) -> CGRect {
        let text = item.command.text ?? ""
        let b = ScreenRect(bounds)
        if item.command.shape == .answer {
            let size = answerSize(text)
            let near: ScreenRect? =
                isFreeAnswer(item)
                ? nil
                : (item.onElement ? item.place.rect : ScreenRect(x: item.place.anchor.x, y: item.place.anchor.y, width: 0, height: 0))
            return CGRect(
                OverlayGeometry.placeCard(size: ScreenSize(width: size.width, height: size.height), near: near, in: b))
        }
        let size = noteSize(text)
        let near: ScreenRect =
            item.onElement
            ? item.place.rect
            : ScreenRect(x: item.place.anchor.x - 1, y: item.place.anchor.y - 1, width: 2, height: 2)
        return CGRect(
            OverlayGeometry.placeCard(
                size: ScreenSize(width: size.width, height: size.height), near: near, in: b, margin: 8, topInset: 8))
    }

    /// True when `item` shows on the display `bounds`. Shapes show on every
    /// display they touch (each panel clips them); a card belongs to the one
    /// display of its anchor, so it is never split or drawn twice.
    static func shows(_ item: DrawItem, on bounds: CGRect, displays: [DisplayGeometry]) -> Bool {
        if isCard(item) {
            let p = item.place.anchor
            guard let home = OverlayGeometry.display(for: p, in: displays) else { return bounds.contains(CGPoint(p)) }
            return CGRect(OverlayGeometry.frame(of: home)) == bounds
        }
        return bounds.intersects(CGRect(item.place.rect).insetBy(dx: -40, dy: -40)) || bounds.contains(CGPoint(item.place.anchor))
    }

    /// Everything an item covers on screen (shape, caption, badge, card), for
    /// the password-field check.
    static func cover(of item: DrawItem, bounds: CGRect?) -> [CGRect] {
        let p = item.place
        let a = CGPoint(p.anchor)
        var out: [CGRect] = []
        switch item.command.shape {
        case .step:
            out.append(CGRect(x: a.x - DrawStyle.badge / 2, y: a.y - DrawStyle.badge / 2, width: DrawStyle.badge, height: DrawStyle.badge))
        case .label:
            out.append(labelRect(item.command.text ?? "", icon: item.command.icon, at: a))
        case .text:
            out.append(textRect(item.command.text ?? "", at: a))
        case .card, .answer:
            if let b = bounds { out.append(cardRect(for: item, bounds: b)) }
        default:
            out.append(CGRect(p.rect).insetBy(dx: -4, dy: -4))
        }
        if let l = item.command.label, !l.isEmpty, item.command.shape != .label, !isCard(item) {
            out.append(labelRect(l, icon: nil, at: labelAnchor(for: item, bounds: bounds)))
        }
        return out
    }
}
