// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// A value in a command's argument map.
public indirect enum WireValue: Hashable, Sendable {
    case bool(Bool)
    case int(Int)
    case string(String)
    case list([WireValue])
}

extension Command {
    /// The command as Freefall's brain names it: a verb (`click`, `el_press`,
    /// `el_box`, `point_at`, ...) and an argument map with Freefall's keys.
    /// Element commands carry `el` (the number) and `table` (the table id).
    /// Used to compare with the parity data and by rules ported from Freefall
    /// that read verbs and arguments.
    public var wire: (verb: String, args: [String: WireValue]) {
        switch self {
        case .move(let x, let y): ("move", ["x": .int(x), "y": .int(y)])
        case .double(let x, let y): ("double", ["x": .int(x), "y": .int(y)])
        case .click(let x, let y, let b, let n):
            ("click", ["x": .int(x), "y": .int(y), "button": .string(b.rawValue), "count": .int(n)])
        case .drag(let x1, let y1, let x2, let y2):
            ("drag", ["x1": .int(x1), "y1": .int(y1), "x2": .int(x2), "y2": .int(y2)])
        case .scroll(let x, let y, let dx, let dy):
            ("scroll", ["x": .int(x), "y": .int(y), "dx": .int(dx), "dy": .int(dy)])
        case .type(let t): ("type", ["text": .string(t)])
        case .press(let keys): ("press", ["keys": .list(keys.map(WireValue.string))])
        case .hold(let k): ("hold", ["key": .string(k), "modifier": .bool(Keys.isModifier(k))])
        case .release(let k): ("release", ["key": .string(k), "modifier": .bool(Keys.isModifier(k))])
        case .releaseAll: ("release", ["key": .string("all")])
        case .holdMouse(let b):
            ("hold", ["key": .string("mouse"), "button": .string(b.rawValue), "modifier": .bool(false)])
        case .releaseMouse(let b):
            ("release", ["key": .string("mouse"), "button": .string(b.rawValue), "modifier": .bool(false)])
        case .wait(let ms): ("wait", ["ms": .int(ms)])
        case .inspect(let x, let y, let w, let h): ("inspect", ["x": .int(x), "y": .int(y), "w": .int(w), "h": .int(h)])
        case .copy(let x, let y, let w, let h): ("copy", ["x": .int(x), "y": .int(y), "w": .int(w), "h": .int(h)])
        case .say(let t): ("say", ["text": .string(t)])
        case .note(let t): ("note", ["text": .string(t)])
        case .done(let t): ("done", ["text": .string(t)])
        case .open(let t): ("open", ["text": .string(t)])
        case .pointText(let t): ("point", ["text": .string(t)])
        case .task(.add(let t)): ("task", ["op": .string("add"), "text": .string(t)])
        case .task(.activate(let id)): ("task", ["op": .string("activate"), "id": .int(id)])
        case .task(.done(let id)): ("task", ["op": .string("done"), "id": .int(id)])
        case .pointAt(let x, let y, let l): ("point_at", ["x": .int(x), "y": .int(y), "label": .string(l)])
        case .pressElement(let e): ("el_press", Self.elementArgs(e))
        case .focusElement(let e): ("el_focus", Self.elementArgs(e))
        case .typeElement(let e, let t): ("el_type", Self.elementArgs(e).merging(["text": .string(t)]) { a, _ in a })
        case .pointElement(let e, let l):
            ("el_point", Self.elementArgs(e).merging(["label": .string(l)]) { a, _ in a })
        case .draw(let d): (d.element == nil ? d.shape.rawValue : "el_" + d.shape.rawValue, Self.drawArgs(d))
        case .clearDrawings: ("clear", [:])
        case .ask(let q, let options): ("ask", ["question": .string(q), "options": .list(options.map(WireValue.string))])
        case .plan(let steps): ("plan", ["steps": .list(steps.map(WireValue.string))])
        }
    }

    private static func elementArgs(_ e: ElementRef) -> [String: WireValue] {
        ["el": .int(e.number), "table": .string(e.table)]
    }

    private static func drawArgs(_ d: DrawCommand) -> [String: WireValue] {
        var a: [String: WireValue] = [:]
        if let e = d.element { a.merge(elementArgs(e)) { x, _ in x } }
        func put(_ k: String, _ v: Int?) { if let v { a[k] = .int(v) } }
        func put(_ k: String, _ v: String?) { if let v { a[k] = .string(v) } }
        put("n", d.stepNumber)
        put("x", d.x)
        put("y", d.y)
        put("w", d.width)
        put("h", d.height)
        put("r", d.radius)
        put("x1", d.x1)
        put("y1", d.y1)
        put("x2", d.x2)
        put("y2", d.y2)
        if let pts = d.points { a["pts"] = .list(pts.map { .list([.int($0.x), .int($0.y)]) }) }
        if let moves = d.moves { a["moves"] = .list(moves.map { .list([.int($0.x), .int($0.y)]) }) }
        put("label", d.label)
        put("text", d.text)
        put("id", d.id)
        put("color", d.color)
        put("icon", d.icon)
        put("width", d.lineWidth)
        put("speed", d.speed)
        if d.straight { a["straight"] = .bool(true) }
        if d.keep { a["keep"] = .bool(true) }
        return a
    }
}
