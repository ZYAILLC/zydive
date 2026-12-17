import Foundation

// Geometry in screen points (Quartz global coordinates: origin at the main
// display's top-left, Y down). AppCore uses Foundation only, which has no
// CoreGraphics geometry functions, so these small value types carry what the
// drawing rules need. The overlay converts them to CGRect and CGPoint.

public struct ScreenPoint: Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public static let zero = ScreenPoint(x: 0, y: 0)
}

public struct ScreenSize: Hashable, Sendable {
    public var width: Double
    public var height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}

/// An axis-aligned rectangle; `x`/`y` is its top-left corner.
public struct ScreenRect: Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var minX: Double { min(x, x + width) }
    public var maxX: Double { max(x, x + width) }
    public var minY: Double { min(y, y + height) }
    public var maxY: Double { max(y, y + height) }
    public var midX: Double { (minX + maxX) / 2 }
    public var midY: Double { (minY + maxY) / 2 }
    public var origin: ScreenPoint { ScreenPoint(x: minX, y: minY) }

    /// Shrunk by `dx`, `dy` on each side (grown when negative).
    public func insetBy(dx: Double, dy: Double) -> ScreenRect {
        ScreenRect(x: minX + dx, y: minY + dy, width: abs(width) - 2 * dx, height: abs(height) - 2 * dy)
    }

    public func offsetBy(dx: Double, dy: Double) -> ScreenRect {
        ScreenRect(x: x + dx, y: y + dy, width: width, height: height)
    }

    /// Left and top edges inside, right and bottom edges outside.
    public func contains(_ p: ScreenPoint) -> Bool {
        p.x >= minX && p.x < maxX && p.y >= minY && p.y < maxY
    }

    /// True when the rectangles overlap or touch.
    public func intersects(_ other: ScreenRect) -> Bool {
        Swift.max(minX, other.minX) <= Swift.min(maxX, other.maxX)
            && Swift.max(minY, other.minY) <= Swift.min(maxY, other.maxY)
    }
}
