import Foundation

/// An axis-aligned rectangle in screenshot pixels: origin at the top-left of
/// the frame, Y down. `x`/`y` are inclusive, `x + width`/`y + height` exclusive.
public struct PixelRect: Hashable, Sendable, Codable {
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int

    /// Negative sizes are clamped to zero so an empty rectangle never reports
    /// a negative area.
    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = max(0, width)
        self.height = max(0, height)
    }

    public var maxX: Int { x + width }
    public var maxY: Int { y + height }
    public var area: Int { width * height }
    public var isEmpty: Bool { width == 0 || height == 0 }
    public var center: (x: Int, y: Int) { (x + width / 2, y + height / 2) }

    public func contains(x px: Int, y py: Int) -> Bool {
        px >= x && px < maxX && py >= y && py < maxY
    }

    /// The overlapping part, or nil when the rectangles do not overlap.
    public func intersection(_ other: PixelRect) -> PixelRect? {
        let x0 = max(x, other.x), y0 = max(y, other.y)
        let x1 = min(maxX, other.maxX), y1 = min(maxY, other.maxY)
        guard x1 > x0, y1 > y0 else { return nil }
        return PixelRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// The smallest rectangle containing both. An empty rectangle contributes nothing.
    public func union(_ other: PixelRect) -> PixelRect {
        if isEmpty { return other }
        if other.isEmpty { return self }
        let x0 = min(x, other.x), y0 = min(y, other.y)
        return PixelRect(x: x0, y: y0, width: max(maxX, other.maxX) - x0, height: max(maxY, other.maxY) - y0)
    }

    /// Grown by `margin` on every side (shrunk when negative), clipped to
    /// `bounds` when given.
    public func expanded(by margin: Int, within bounds: PixelRect? = nil) -> PixelRect {
        let grown = PixelRect(x: x - margin, y: y - margin, width: width + 2 * margin, height: height + 2 * margin)
        guard let bounds else { return grown }
        return grown.intersection(bounds) ?? PixelRect(x: grown.x, y: grown.y, width: 0, height: 0)
    }
}
