// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// One OS input event. A pure value, so dry runs, tests and the live input
/// backends see exactly the same plan.
public struct OSEvent: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case mouseMove = "mouse_move", mouseDown = "mouse_down", mouseUp = "mouse_up", mouseDrag = "mouse_drag"
        case keyDown = "key_down", keyUp = "key_up", scroll, unicode, sleep
    }

    public var kind: Kind
    /// Global points; nil means "where the pointer is".
    public var x: Double?
    public var y: Double?
    /// `left`, `right` or `middle`.
    public var button: String
    public var clickState: Int
    public var keyCode: UInt16?
    public var key: String?
    public var flags: UInt64
    public var text: String?
    /// Scroll lines (negative is down).
    public var dx: Int
    public var dy: Int
    public var ms: Int

    public init(
        _ kind: Kind, x: Double? = nil, y: Double? = nil, button: String = "left", clickState: Int = 1,
        key: String? = nil, flags: UInt64 = 0, text: String? = nil, dx: Int = 0, dy: Int = 0, ms: Int = 0
    ) {
        self.kind = kind
        self.x = x
        self.y = y
        self.button = button
        self.clickState = clickState
        self.key = key
        self.keyCode = key.flatMap(Keys.code)
        self.flags = flags
        self.text = text
        self.dx = dx
        self.dy = dy
        self.ms = ms
    }

    /// The event as dry runs and logs print it.
    public var describe: String {
        let fl = flags != 0 ? " flags=0x" + String(flags, radix: 16) : ""
        func one(_ v: Double) -> String { String(format: "%.1f", v) }
        switch kind {
        case .mouseMove, .mouseDown, .mouseUp, .mouseDrag:
            let place = if let x, let y { "\(one(x)),\(one(y))" } else { "cursor" }
            let extra = kind == .mouseMove ? "" : " " + button
            let n = (kind == .mouseDown || kind == .mouseUp) && clickState > 1 ? " n=\(clickState)" : ""
            return "\(kind.rawValue)(\(place))\(extra)\(n)\(fl)"
        case .keyDown, .keyUp:
            let code = String(keyCode ?? 0, radix: 16)
            return "\(kind.rawValue)(\(key ?? "None")=0x\(code.count < 2 ? "0" + code : code))\(fl)"
        case .scroll:
            return "scroll(\(one(x ?? 0)),\(one(y ?? 0)) dx=\(dx) dy=\(dy))"
        case .unicode:
            let t = (text ?? "").scalars
            return "unicode(\(Py.repr(Array(t.prefix(40))))\(t.count > 40 ? "..." : ""))"
        case .sleep:
            return "sleep(\(ms)ms)"
        }
    }
}

/// Keys and the mouse button held by earlier lines, keys in press order.
public struct HeldState: Equatable, Sendable {
    public var keys: [String] = []
    /// The held button's name; an empty name holds nothing.
    public var button: String?

    public init(keys: [String] = [], button: String? = nil) {
        self.keys = keys
        self.button = button
    }

    /// The held mouse button, if any.
    public var heldButton: String? { button.flatMap { $0.isEmpty ? nil : $0 } }
    public var modifiers: [String] { keys.filter(Keys.isModifier) }
    public var flags: UInt64 { Keys.flags(for: modifiers) }
    public var isEmpty: Bool { keys.isEmpty && heldButton == nil }
    /// Names for logs and feedback, e.g. `["shift", "mouse_left"]`.
    public var names: [String] { keys + (heldButton.map { ["mouse_\($0)"] } ?? []) }

    public var describe: String {
        let parts = keys + (heldButton.map { ["mouse:\($0)"] } ?? [])
        return parts.isEmpty ? "none" : parts.joined(separator: ", ")
    }
}

/// What one command does to the mouse and keyboard, before it becomes events.
public enum InputStep: Equatable, Sendable {
    case move(x: Double, y: Double)
    case click(x: Double, y: Double, button: String, count: Int)
    case drag(x1: Double, y1: Double, x2: Double, y2: Double)
    case scroll(x: Double, y: Double, dx: Double, dy: Double)
    case type(String)
    case press([String])
    case holdKey(String)
    case releaseKey(String)
    case holdMouse(button: String)
    case releaseMouse
    case releaseAll
    case sleep(milliseconds: Int)
}

/// Translates commands into OS input events. Hold and release update `held`.
public enum EventPlanner {
    /// Screenshot pixels per scroll line.
    public static let scrollPixelsPerLine = 40.0
    /// UTF-16 units per `unicode` event: `CGEventKeyboardSetUnicodeString`
    /// takes at most 20.
    public static let typeChunkUnits = 20
    public static let dragSteps = 8

    public enum PlanError: Error, Equatable, Sendable {
        /// A pointer command without a frame mapping.
        case noMapping
        /// A key without a key code.
        case invalid
    }

    /// The input a command makes; nil for commands without OS input (speech,
    /// notes, drawings, element actions done through accessibility, `open`,
    /// `copy`, `inspect`, ...).
    public static func step(for command: Command) -> InputStep? {
        switch command {
        case .move(let x, let y): .move(x: Double(x), y: Double(y))
        case .click(let x, let y, let b, let n): .click(x: Double(x), y: Double(y), button: b.rawValue, count: n)
        case .double(let x, let y): .click(x: Double(x), y: Double(y), button: "left", count: 2)
        case .drag(let x1, let y1, let x2, let y2): .drag(x1: Double(x1), y1: Double(y1), x2: Double(x2), y2: Double(y2))
        case .scroll(let x, let y, let dx, let dy): .scroll(x: Double(x), y: Double(y), dx: Double(dx), dy: Double(dy))
        case .type(let t): .type(t)
        case .press(let keys): .press(keys)
        case .hold(let k): .holdKey(k)
        case .release(let k): .releaseKey(k)
        case .releaseAll: .releaseAll
        case .holdMouse(let b): .holdMouse(button: b.rawValue)
        case .releaseMouse: .releaseMouse
        case .wait(let ms): .sleep(milliseconds: ms)
        default: nil
        }
    }

    public static func plan(_ command: Command, mapping: Mapping?, held: inout HeldState) throws(PlanError) -> [OSEvent] {
        guard let s = step(for: command) else { return [] }
        return try plan(s, mapping: mapping, held: &held)
    }

    public static func plan(_ step: InputStep, mapping: Mapping?, held: inout HeldState) throws(PlanError) -> [OSEvent] {
        let f = held.flags
        func at(_ x: Double, _ y: Double) throws(PlanError) -> (Double, Double) {
            guard let m = mapping else { throw .noMapping }
            let p = m.toGlobal(x, y)
            return (p.x, p.y)
        }
        func key(_ kind: OSEvent.Kind, _ k: String, _ flags: UInt64) throws(PlanError) -> OSEvent {
            guard Keys.code(k) != nil else { throw .invalid }
            return OSEvent(kind, key: k, flags: flags)
        }
        switch step {
        case .move(let x, let y):
            let (gx, gy) = try at(x, y)
            if let b = held.heldButton { return [OSEvent(.mouseDrag, x: gx, y: gy, button: b, flags: f)] }  // a drag
            return [OSEvent(.mouseMove, x: gx, y: gy, flags: f)]
        case .click(let x, let y, let b, let count):
            let (gx, gy) = try at(x, y)
            var evs = [OSEvent(.mouseMove, x: gx, y: gy, flags: f)]
            if count >= 1 {
                for n in 1...count {
                    evs.append(OSEvent(.mouseDown, x: gx, y: gy, button: b, clickState: n, flags: f))
                    evs.append(OSEvent(.mouseUp, x: gx, y: gy, button: b, clickState: n, flags: f))
                }
            }
            return evs
        case .drag(let x1, let y1, let x2, let y2):
            let (ax, ay) = try at(x1, y1)
            let (bx, by) = try at(x2, y2)
            var evs = [
                OSEvent(.mouseMove, x: ax, y: ay, flags: f), OSEvent(.mouseDown, x: ax, y: ay, flags: f),
                OSEvent(.sleep, ms: 50),
            ]
            let steps = Double(dragSteps)
            for i in 1...dragSteps {
                let t = Double(i)
                evs.append(OSEvent(.mouseDrag, x: ax + (bx - ax) * t / steps, y: ay + (by - ay) * t / steps, flags: f))
                evs.append(OSEvent(.sleep, ms: 12))
            }
            evs.append(OSEvent(.mouseUp, x: bx, y: by, flags: f))
            return evs
        case .scroll(let x, let y, let dx, let dy):
            let (gx, gy) = try at(x, y)
            // Pixel deltas in screenshot space: positive dy scrolls down.
            return [
                OSEvent(.mouseMove, x: gx, y: gy, flags: f),
                OSEvent(.scroll, x: gx, y: gy, flags: f, dx: scrollLines(dx), dy: scrollLines(dy)),
            ]
        case .type(let text):
            return typeChunks(text).map { OSEvent(.unicode, flags: f, text: $0) }
        case .press(let keys):
            let mods = keys.filter(Keys.isModifier)
            let mains = keys.filter { !Keys.isModifier($0) }
            let all = f | Keys.flags(for: mods)
            var evs: [OSEvent] = []
            var acc = f
            for m in mods {
                acc |= Keys.flags(for: [m])
                evs.append(try key(.keyDown, m, acc))
            }
            for k in mains {
                evs.append(try key(.keyDown, k, all))
                evs.append(try key(.keyUp, k, all))
            }
            for m in mods.reversed() {
                acc &= ~Keys.flags(for: [m]) | f
                evs.append(try key(.keyUp, m, acc))
            }
            return evs
        case .holdMouse(let b):
            if held.heldButton != nil { return [] }
            held.button = b
            return [OSEvent(.mouseDown, button: b, flags: f)]
        case .releaseMouse:
            guard let b = held.heldButton else { return [] }
            held.button = nil
            return [OSEvent(.mouseUp, button: b, flags: f)]
        case .holdKey(let k):
            if held.keys.contains(k) { return [] }
            held.keys.append(k)
            return [try key(.keyDown, k, held.flags)]
        case .releaseKey(let k):
            guard let i = held.keys.firstIndex(of: k) else { return [] }
            held.keys.remove(at: i)
            return [try key(.keyUp, k, held.flags)]
        case .releaseAll:
            return try releaseAll(&held)
        case .sleep(let ms):
            return [OSEvent(.sleep, ms: ms)]
        }
    }

    /// Let go of everything held: the mouse button first, then keys, newest
    /// first. `at` (global points) is where the button went down: the
    /// button is dragged back there and let go there, since a button acts
    /// where it is released. Without it the button goes up wherever the
    /// pointer is.
    public static func releaseAll(_ held: inout HeldState, at: (x: Double, y: Double)? = nil) throws(PlanError)
        -> [OSEvent]
    {
        var evs: [OSEvent] = []
        if let b = held.heldButton {
            if let p = at {
                evs.append(OSEvent(.mouseDrag, x: p.x, y: p.y, button: b, flags: held.flags))
                evs.append(OSEvent(.mouseUp, x: p.x, y: p.y, button: b, flags: held.flags))
            } else {
                evs.append(OSEvent(.mouseUp, button: b))
            }
            held.button = nil
        }
        while let k = held.keys.popLast() {
            guard Keys.code(k) != nil else { throw .invalid }
            evs.append(OSEvent(.keyUp, key: k, flags: held.flags))
        }
        return evs
    }

    /// `-round(d / 40)` scroll lines, at least one line for a small non-zero
    /// delta; negative is down.
    static func scrollLines(_ d: Double) -> Int {
        if d == 0 { return 0 }
        let n = -Py.round(d / scrollPixelsPerLine)
        if n == 0 { return d > 0 ? -1 : 1 }
        return n
    }

    /// Text split into pieces of at most 20 UTF-16 units, never inside a
    /// character (an emoji or a letter with its accents stays whole).
    static func typeChunks(_ text: String) -> [String] {
        var out: [String] = []
        var chunk = ""
        var units = 0
        for ch in text {
            let u = ch.utf16.count
            if units + u > typeChunkUnits, !chunk.isEmpty {
                out.append(chunk)
                chunk = ""
                units = 0
            }
            chunk.append(ch)
            units += u
        }
        if !chunk.isEmpty { out.append(chunk) }
        return out
    }
}
