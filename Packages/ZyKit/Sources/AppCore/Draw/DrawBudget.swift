// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// How much a model may draw, checked before a drawing line goes to the overlay:
///
/// - `perTurn` drawing lines in one model turn,
/// - `perWindow` in any `windowSeconds` (a stuck model cannot flood the screen),
/// - `maxKept` kept drawings at once (`clear` and `erase` free them),
/// - `answersPerTurn` answer cards in one turn.
///
/// The overlay keeps its own limits too (`DrawBoard`). Refusals are fixed
/// English for the model.
public struct DrawBudget: Equatable, Sendable {
    public var perTurn = 12
    public var perWindow = 24
    public var windowSeconds = 10.0
    public var maxKept = 8
    public var answersPerTurn = 2

    /// When the drawings within the window went out (session clock seconds).
    public private(set) var times: [Double] = []
    public private(set) var turnCount = 0
    public private(set) var turnAnswers = 0
    /// The `@id`s of kept drawings.
    public private(set) var kept: Set<String> = []
    /// Kept drawings without an `@id`.
    public private(set) var keptAnonymous = 0

    public init() {}

    public mutating func newTurn() {
        turnCount = 0
        turnAnswers = 0
    }

    /// nil when the drawing may go out (it is then counted), else why not.
    /// Commands that are not drawings are not counted and always pass.
    public mutating func check(_ command: Command, now: Double) -> String? {
        switch command {
        case .draw(let d): check(verb: d.shape.rawValue, id: d.id, keep: d.keep, now: now)
        case .clearDrawings: check(verb: "clear", id: nil, keep: false, now: now)
        default: nil
        }
    }

    /// The same check by verb (`box`, `el_box`, `answer`, `erase`, `clear`, ...).
    public mutating func check(verb: String, id: String?, keep: Bool, now: Double) -> String? {
        let verb = Self.baseVerb(verb)
        let name = id.flatMap { $0.isEmpty ? nil : $0 }
        if verb == "clear" {
            kept.removeAll()
            keptAnonymous = 0
            return nil
        }
        if verb == "erase" {
            if let id { kept.remove(id) }
            return nil
        }
        times.removeAll { now - $0 >= windowSeconds }
        if turnCount >= perTurn {
            return "too many drawings this turn (at most \(perTurn)); clear or erase first"
        }
        if times.count >= perWindow {
            return "drawing too fast (at most \(perWindow) in \(String(format: "%.0f", windowSeconds)) s)"
        }
        if verb == "answer" && turnAnswers >= answersPerTurn {
            return "at most \(answersPerTurn) answer cards per turn"
        }
        if keep {
            if !(name.map(kept.contains) ?? false) && kept.count + keptAnonymous >= maxKept {
                return "at most \(maxKept) kept drawings; erase or clear first"
            }
            if let name { kept.insert(name) } else { keptAnonymous += 1 }
        } else if let name {
            kept.remove(name)  // redrawn without keep: it fades now
        }
        turnCount += 1
        if verb == "answer" { turnAnswers += 1 }
        times.append(now)
        return nil
    }

    /// The user wiped the drawings (Esc, the menu): nothing is kept any more.
    public mutating func cleared() {
        kept.removeAll()
        keptAnonymous = 0
    }

    /// A kept drawing counted by `check` never stayed on screen (a later
    /// check or the overlay refused it): its kept slot is free again.
    public mutating func release(_ command: Command) {
        if case .draw(let d) = command { release(verb: d.shape.rawValue, id: d.id, keep: d.keep) }
    }

    public mutating func release(verb: String, id: String?, keep: Bool) {
        let verb = Self.baseVerb(verb)
        guard keep, verb != "clear", verb != "erase" else { return }
        if let id, !id.isEmpty {
            kept.remove(id)
        } else if keptAnonymous > 0 {
            keptAnonymous -= 1
        }
    }

    /// The user dismissed drawings (a click, the menu): named ones free their
    /// kept slot; an unnamed one frees one unnamed slot.
    public mutating func dismissed(_ ids: [String]) {
        if !ids.isEmpty {
            kept.subtract(ids)
        } else if keptAnonymous > 0 {
            keptAnonymous -= 1
        }
    }

    /// `el_box` -> `box`.
    static func baseVerb(_ verb: String) -> String {
        guard verb.hasPrefix("el_"), let shape = DrawCommand.Shape(rawValue: String(verb.dropFirst(3))),
            shape.takesElement
        else { return verb }
        return shape.rawValue
    }
}
