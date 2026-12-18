import Foundation

/// Where an action run in the background lands, in global points, so the
/// indicator pointer can show it while the user's own pointer stays put.
/// Shows only; nothing here acts.
public enum ClickMark {
    /// The point `command` clicks or presses on `frame` (an element by its
    /// centre in `table`), or nil for actions that land nowhere in
    /// particular (keys, typing into the focus, scrolling, waiting) and for
    /// an element that is not in `table`.
    public static func point(of command: Command, frame: Frame?, table: ElementTable?) -> ScreenPoint? {
        guard let frame else { return nil }
        let m = frame.mapping
        switch command {
        case .click(let x, let y, _, _), .double(let x, let y):
            let p = m.toGlobal(Double(x), Double(y))
            return ScreenPoint(x: p.x, y: p.y)
        case .pressElement(let ref), .typeElement(let ref, _), .focusElement(let ref):
            guard let table, table.id == ref.table, let rect = table[ref.number]?.rect else { return nil }
            let r = OverlayMark.points(of: rect, mapping: m)
            return ScreenPoint(x: r.midX, y: r.midY)
        default:
            return nil
        }
    }
}
