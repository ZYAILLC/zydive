import Foundation

extension DrawOp {
    /// The drawing op for a show line (`point`, a drawing, `clear`) planned
    /// on `frame` with `table`: the parsed command, and where it goes. A
    /// `#N` line carries its element's rectangle from the table it was
    /// planned on.
    public static func shown(_ line: ParsedLine, frame: Frame?, table: ElementTable?, pid: pid_t?) -> DrawOp {
        var place: DrawPlace?
        if let frame {
            let element = line.command.element.flatMap { ref -> PixelRect? in
                guard let table, table.id == ref.table else { return nil }
                return table.items[ref.number]?.rect
            }
            place = DrawPlace(mapping: frame.mapping, element: element, pid: pid)
        }
        return DrawOp(line: line.canonical, command: line.command, place: place)
    }
}

/// What the drawing overlay does with one `DrawOp`, in global points. The
/// app turns these into overlay calls; nothing here acts on any app.
public enum OverlayMark: Equatable, Sendable {
    /// Draw the shape. `mapping` turns its pixel coordinates into points;
    /// `element` is the frame of the `#N` element it is on, in points.
    case draw(DrawCommand, mapping: Mapping?, element: ScreenRect?, pid: pid_t?)
    /// The indicator pointer glides to a point and shows the label; the
    /// user's own pointer does not move.
    case point(ScreenPoint, label: String?)
    /// Remove every drawing.
    case clear
    /// Nothing can be shown: no command, no place for it, or a line that
    /// names a place only in words.
    case none

    public init(_ op: DrawOp) {
        guard let command = op.command else {
            self = .none
            return
        }
        let mapping = op.place?.mapping
        let element = op.place.flatMap { p in p.element.map { Self.points(of: $0, mapping: p.mapping) } }
        switch command {
        case .draw(let d):
            if d.element != nil, element == nil {
                self = .none
            } else if d.element == nil, mapping == nil, !(d.shape == .answer && d.x == nil) {
                self = .none
            } else {
                self = .draw(d, mapping: mapping, element: element, pid: op.place?.pid)
            }
        case .pointAt(let x, let y, let label):
            guard let mapping else {
                self = .none
                return
            }
            let p = mapping.toGlobal(Double(x), Double(y))
            self = .point(ScreenPoint(x: p.x, y: p.y), label: label.isEmpty ? nil : label)
        case .pointElement(_, let label):
            guard let element else {
                self = .none
                return
            }
            self = .point(ScreenPoint(x: element.midX, y: element.midY), label: label.isEmpty ? nil : label)
        case .clearDrawings:
            self = .clear
        default:
            self = .none
        }
    }

    /// A rectangle of screenshot pixels in global points: from the corner
    /// of its first pixel to the far corner of its last.
    static func points(of r: PixelRect, mapping m: Mapping) -> ScreenRect {
        let sx = m.display.widthPt / Double(m.shotW)
        let sy = m.display.heightPt / Double(m.shotH)
        return ScreenRect(
            x: m.display.x + Double(r.x) * sx, y: m.display.y + Double(r.y) * sy, width: Double(r.width) * sx,
            height: Double(r.height) * sy)
    }
}
