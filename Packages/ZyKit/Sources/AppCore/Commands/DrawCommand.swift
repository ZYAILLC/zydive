// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// A point or a step in screenshot pixels, as drawing lines carry them.
public struct DrawPoint: Hashable, Sendable {
    public var x: Int
    public var y: Int

    public init(_ x: Int, _ y: Int) {
        self.x = x
        self.y = y
    }
}

/// One drawing line: a shape, ink or the answer card on the overlay. It
/// never acts on an app. Geometry is in screenshot pixels; which fields are
/// set depends on the shape (as written by the model):
///
///     box|highlight|ellipse X Y W H   circle X Y R   line|arrow X1 Y1 X2 Y2
///     stroke X1 Y1 X2 Y2 ...          pen|marker X Y DX DY ...
///     step K X Y   label|card|text X Y "text"   erase X Y W H | erase @id
///     answer ["text"] [X Y]           box #N, circle #N, step K #N, ...
public struct DrawCommand: Hashable, Sendable {
    public enum Shape: String, Hashable, Sendable, CaseIterable {
        case box, highlight, circle, ellipse, line, arrow, stroke, step, label, card, text, pen, marker, erase, answer

        /// Shapes that can be drawn around an element instead of coordinates.
        public var takesElement: Bool {
            switch self {
            case .box, .highlight, .circle, .ellipse, .arrow, .step, .label, .card, .answer: true
            default: false
            }
        }
    }

    public var shape: Shape
    /// Drawn on this element instead of at coordinates.
    public var element: ElementRef?
    /// The number of a `step` badge, 1...99.
    public var stepNumber: Int?
    public var x: Int?
    public var y: Int?
    public var width: Int?
    public var height: Int?
    public var radius: Int?
    public var x1: Int?
    public var y1: Int?
    public var x2: Int?
    public var y2: Int?
    /// `stroke` points.
    public var points: [DrawPoint]?
    /// `pen` and `marker` moves (DX, DY) from `x`, `y`.
    public var moves: [DrawPoint]?
    /// The caption of a box, circle, arrow, ... (may be empty).
    public var label: String?
    /// The text of `label`, `card`, `text` and `answer`.
    public var text: String?
    /// `@id`: names the drawing so it can be replaced or erased.
    public var id: String?
    /// A color name or `#rrggbb[aa]`, lowercased.
    public var color: String?
    /// An SF Symbol name (`label`, `card`, `step`, `answer`).
    public var icon: String?
    /// `width=N`, 1...24.
    public var lineWidth: Int?
    /// `speed=N` (points per second) for strokes and ink, 50...4000.
    public var speed: Int?
    /// `straight` arrow.
    public var straight: Bool
    /// `keep`: stays until cleared or erased.
    public var keep: Bool

    public init(shape: Shape) {
        self.shape = shape
        self.straight = false
        self.keep = false
    }
}
