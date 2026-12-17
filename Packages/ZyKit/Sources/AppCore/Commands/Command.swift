// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

public enum MouseButton: String, Hashable, Sendable, Codable, CaseIterable {
    case left, right, middle
}

/// An element of the round's element table, by its `#N` and the table's id.
/// A `#N` is only valid against the table it was planned on.
public struct ElementRef: Hashable, Sendable {
    public let number: Int
    public let table: String

    public init(number: Int, table: String) {
        self.number = number
        self.table = table
    }
}

/// `task add "..."`, `task activate N`, `task done N`. With a `plan`, N is
/// the step's position in it (from 1).
public enum TaskOp: Hashable, Sendable {
    case add(String)
    case activate(Int)
    case done(Int)
}

/// One command the model, an instant command or an external tool asked for.
/// Coordinates are always screenshot pixels: lines written on the 0-1000
/// grid are converted before they become commands.
public enum Command: Hashable, Sendable {
    /// `move X Y`.
    case move(x: Int, y: Int)
    /// `click X Y [left|right|middle] [xN]`, N in 1...3.
    case click(x: Int, y: Int, button: MouseButton, count: Int)
    /// `double X Y`.
    case double(x: Int, y: Int)
    /// `drag X1 Y1 X2 Y2`.
    case drag(x1: Int, y1: Int, x2: Int, y2: Int)
    /// `scroll X Y DX DY`; DY > 0 scrolls down.
    case scroll(x: Int, y: Int, dx: Int, dy: Int)
    /// `type "text"` into the focused element.
    case type(String)
    /// `press KEY[+KEY]`, canonical key names.
    case press(keys: [String])
    /// `hold KEY`.
    case hold(key: String)
    /// `release KEY`.
    case release(key: String)
    /// `release all`.
    case releaseAll
    /// `hold mouse [button]`.
    case holdMouse(MouseButton)
    /// `release mouse [button]` (the button held is released, whatever is named).
    case releaseMouse(MouseButton)
    /// `wait MS`, 0...10000.
    case wait(milliseconds: Int)
    /// `inspect X Y W H`: zoom into a region for the next round.
    case inspect(x: Int, y: Int, width: Int, height: Int)
    /// `copy X Y W H`: put that part of the screenshot on the clipboard.
    case copy(x: Int, y: Int, width: Int, height: Int)
    /// `say "short text"` to the user.
    case say(String)
    /// `note "text"` to remember for later rounds.
    case note(String)
    /// `done "summary"`.
    case done(String)
    case task(TaskOp)
    /// `open "app, folder, http(s) link or mailto draft"`.
    case open(String)
    /// `point "instruction"`: the pointer-model form of `point`. ZyDive has
    /// no pointer model; the line parses (as in Freefall) but is not acted on.
    case pointText(String)
    /// `point X Y ["label"]`: show a place; never acts.
    case pointAt(x: Int, y: Int, label: String)
    /// `press #N` / `click #N`.
    case pressElement(ElementRef)
    /// `type #N "text"`.
    case typeElement(ElementRef, text: String)
    /// `focus #N`.
    case focusElement(ElementRef)
    /// `point #N ["label"]`. `label` is what is shown: the given label, or
    /// the element's name when none was given.
    case pointElement(ElementRef, label: String)
    /// A drawing or the answer card on the overlay; never acts.
    case draw(DrawCommand)
    /// `clear`: remove the drawings.
    case clearDrawings
    /// `ask "question" ["option" ...]`: a choice only the user can make.
    case ask(question: String, options: [String])
    /// `plan "step" ...`: the steps shown to the user (display only).
    case plan(steps: [String])

    /// The element a command acts on or points at.
    public var element: ElementRef? {
        switch self {
        case .pressElement(let e), .typeElement(let e, _), .focusElement(let e), .pointElement(let e, _): e
        case .draw(let d): d.element
        default: nil
        }
    }

    /// Drawing and pointing lines: shown on the overlay, nothing else.
    public var isShow: Bool {
        switch self {
        case .pointAt, .pointElement, .pointText, .draw, .clearDrawings: true
        default: false
        }
    }
}

/// A command together with the line it came from.
public struct ParsedLine: Sendable {
    /// Unique per parsed line. An `ExecutionPermit` is bound to this id, so a
    /// permit issued for one line can never authorize another line, even one
    /// with identical text.
    public let id: UUID
    public let command: Command
    /// The normalised line (pixels, canonical spelling), used for safety
    /// checks, logs and duplicate detection.
    public let canonical: String
    /// The line as the model wrote it, when the parser rewrote it (grid
    /// coordinates, aliases, spacing); nil when `canonical` is that line.
    public let source: String?
    /// Position of the line within its round, from 0.
    public let index: Int

    /// The line as the model wrote it.
    public var asWritten: String { source ?? canonical }

    public init(id: UUID = UUID(), command: Command, canonical: String, source: String?, index: Int) {
        self.id = id
        self.command = command
        self.canonical = canonical
        self.source = source
        self.index = index
    }

    /// A line whose written form is known; `source` is set only when it
    /// differs from `canonical`.
    public init(id: UUID = UUID(), command: Command, canonical: String, asWritten: String, index: Int) {
        let same = canonical.unicodeScalars.elementsEqual(asWritten.unicodeScalars)
        self.init(id: id, command: command, canonical: canonical, source: same ? nil : asWritten, index: index)
    }
}

/// A line that looked like a command but is not valid. It is never run; the
/// reason goes back to the model (fixed English).
public struct RejectedLine: Hashable, Sendable {
    /// The line after cleanup (bullets, backticks, smart quotes removed).
    public let raw: String
    public let reason: String
    public let index: Int

    public init(raw: String, reason: String, index: Int) {
        self.raw = raw
        self.reason = reason
        self.index = index
    }
}

/// What one line parses to. Prose and blank lines parse to nil instead.
public enum LineResult: Sendable {
    case command(ParsedLine)
    case rejected(RejectedLine)

    public var parsed: ParsedLine? {
        if case .command(let p) = self { return p }
        return nil
    }

    public var rejected: RejectedLine? {
        if case .rejected(let r) = self { return r }
        return nil
    }

    public var index: Int {
        switch self {
        case .command(let p): p.index
        case .rejected(let r): r.index
        }
    }
}
