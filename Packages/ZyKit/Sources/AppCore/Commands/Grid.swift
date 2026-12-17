// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// The 0-1000 grid. Grid lines are checked on the grid (0...1000), then
/// converted to frame pixels and rewritten, so everything after the parser
/// (safety checks, logs, execution) only sees pixels.
public enum Grid {
    public static let size = 1000

    /// A grid coordinate in pixels: `min(size - 1, Int(v / 1000 * size))`,
    /// with `v` clamped to 0...999 first (as Freefall reads the grid).
    public static func toPixels(_ value: Int, size: Int) -> Int {
        let v = min(max(value, 0), Self.size - 1)
        return max(0, min(size - 1, Int(Double(v) / Double(Self.size) * Double(size))))
    }

    /// A grid width or height in pixels, at least 1.
    public static func lengthToPixels(_ value: Int, size: Int) -> Int {
        let v = min(max(value, 0), Self.size)
        return max(1, Py.round(Double(v) / Double(Self.size) * Double(size)))
    }

    /// The canonical line of a pointer command (after its coordinates changed).
    static func format(_ c: Command) -> Scalars? {
        let s: String
        switch c {
        case .move(let x, let y): s = "move \(x) \(y)"
        case .double(let x, let y): s = "double \(x) \(y)"
        case .click(let x, let y, let b, let n): s = "click \(x) \(y) \(b.rawValue)" + (n > 1 ? " x\(n)" : "")
        case .drag(let x1, let y1, let x2, let y2): s = "drag \(x1) \(y1) \(x2) \(y2)"
        case .scroll(let x, let y, let dx, let dy): s = "scroll \(x) \(y) \(dx) \(dy)"
        case .inspect(let x, let y, let w, let h): s = "inspect \(x) \(y) \(w) \(h)"
        case .copy(let x, let y, let w, let h): s = "copy \(x) \(y) \(w) \(h)"
        case .pointAt(let x, let y, let label):
            return "point \(x) \(y)".scalars + (label.isEmpty ? [] : [" "] + LineGrammar.quote(label.scalars))
        default: return nil
        }
        return s.scalars
    }

    /// A command written on the grid, in frame pixels.
    static func toFrame(_ parsed: Parsed, width: Int, height: Int) -> Parsed {
        guard case .command(let c, let raw, let source) = parsed else { return parsed }
        func px(_ v: Int) -> Int { toPixels(v, size: width) }
        func py(_ v: Int) -> Int { toPixels(v, size: height) }
        let converted: Command
        switch c {
        case .draw(let d):
            return DrawLines.toFrame(d, raw: raw, source: source, width: width, height: height)
        case .clearDrawings:
            return .command(c, raw: "clear".scalars, source: source ?? raw)
        case .move(let x, let y): converted = .move(x: px(x), y: py(y))
        case .double(let x, let y): converted = .double(x: px(x), y: py(y))
        case .click(let x, let y, let b, let n): converted = .click(x: px(x), y: py(y), button: b, count: n)
        case .drag(let x1, let y1, let x2, let y2): converted = .drag(x1: px(x1), y1: py(y1), x2: px(x2), y2: py(y2))
        case .scroll(let x, let y, let dx, let dy): converted = .scroll(x: px(x), y: py(y), dx: dx, dy: dy)
        case .pointAt(let x, let y, let label): converted = .pointAt(x: px(x), y: py(y), label: label)
        case .inspect(let x, let y, let w, let h):
            converted = .inspect(
                x: px(x), y: py(y), width: lengthToPixels(w, size: width), height: lengthToPixels(h, size: height))
        case .copy(let x, let y, let w, let h):
            converted = .copy(
                x: px(x), y: py(y), width: lengthToPixels(w, size: width), height: lengthToPixels(h, size: height))
        default:
            return parsed
        }
        return .command(converted, raw: format(converted)!, source: raw)
    }
}
