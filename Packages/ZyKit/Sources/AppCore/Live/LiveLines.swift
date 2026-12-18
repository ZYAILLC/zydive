// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// A target in a line from the realtime model: `@"the Send button"` (a
/// description) or `@t2` (what an earlier `find` returned).
public enum LiveRef: Hashable, Sendable {
    case described(String)
    case found(String)
}

/// Reads and rewrites the realtime model's lines.
///
/// The realtime model never writes coordinates or element numbers: it
/// names targets (`click @"Send"`), they are found here, and the line is
/// rewritten into an ordinary command line (`press #12`, or a point only
/// the local lookup produced) that goes through the same parser, safety
/// gate and command runner as every other line. A line with coordinates or
/// a `#N` the model wrote itself is refused.
public enum LiveLines {
    /// One `@` target and where it sits in the line.
    struct Ref: Hashable {
        let ref: LiveRef
        /// Unicode scalar offsets of the whole `@...` in the line.
        let range: Range<Int>
    }

    /// The line as the parser reads it: bullets, numbering, backticks and
    /// the call form (`click(@"x")`) removed, smart quotes made plain.
    static func clean(_ line: String) -> String {
        LineGrammar.clean(line.scalars).string
    }

    /// The command word of a cleaned line, lowercased, as written (`raw`,
    /// `rightclick`) and with the parser's aliases applied (`click`); nil
    /// when the line does not start with one.
    static func verb(_ line: String) -> (raw: String, verb: String)? {
        guard let m = LineGrammar.verbMatch(line.scalars) else { return nil }
        let lower = m.word.map { Py.isASCIIUpper($0) ? Unicode.Scalar($0.value + 0x20)! : $0 }
        let verb = LineGrammar.alias(lower)
        guard LineGrammar.isVerb(verb) else { return nil }
        return (lower.string, verb.string)
    }

    /// The `@` targets outside quoted text, in order. `@` counts only at the
    /// start of the line or after a space, `(` or `,`.
    static func refs(_ line: String) -> [Ref] {
        let s = Array(line.unicodeScalars)
        var out: [Ref] = []
        var i = 0
        var quoted = false
        while i < s.count {
            let c = s[i]
            if quoted {
                if c == "\\" {
                    i += 2
                    continue
                }
                if c == "\"" { quoted = false }
                i += 1
                continue
            }
            if c == "\"" {
                quoted = true
                i += 1
                continue
            }
            let boundary = i == 0 || s[i - 1] == " " || s[i - 1] == "(" || s[i - 1] == "," || s[i - 1] == "\t"
            if c == "@", boundary, i + 1 < s.count {
                let open = s[i + 1]
                if let close = closing(open) {
                    var j = i + 2
                    var text = String.UnicodeScalarView()
                    var ended = false
                    while j < s.count {
                        if s[j] == "\\", j + 1 < s.count {
                            text.append(s[j + 1])
                            j += 2
                            continue
                        }
                        if s[j] == close {
                            ended = true
                            break
                        }
                        text.append(s[j])
                        j += 1
                    }
                    if ended {
                        out.append(Ref(ref: .described(String(text)), range: i..<(j + 1)))
                        i = j + 1
                        continue
                    }
                } else if open == "t" || open == "T" {
                    var j = i + 2
                    while j < s.count, Py.isDigit(s[j]) { j += 1 }
                    if j > i + 2, j == s.count || !Py.isWord(s[j]) {
                        let id = "t" + String(String.UnicodeScalarView(s[(i + 2)..<j]))
                        out.append(Ref(ref: .found(id), range: i..<j))
                        i = j
                        continue
                    }
                }
            }
            i += 1
        }
        return out
    }

    private static func closing(_ open: Unicode.Scalar) -> Unicode.Scalar? {
        switch open {
        case "\"": "\""
        case "'": "'"
        default: nil
        }
    }

    /// The line with each ref replaced by the text at the same position
    /// (`#12`, `640 400`).
    static func rewrite(_ line: String, refs: [Ref], with texts: [String]) -> String {
        var scalars = Array(line.unicodeScalars)
        // From the end, so earlier ranges stay valid.
        for (ref, text) in zip(refs, texts).reversed() {
            scalars.replaceSubrange(ref.range, with: Array(text.unicodeScalars))
        }
        return String(String.UnicodeScalarView(scalars))
    }

    /// Verbs whose target is written `#N` (the element itself).
    static func elementForm(_ verb: String) -> Bool {
        ["focus", "type", "point"].contains(verb) || DrawLines.isDrawVerb(verb.scalars)
    }

    /// Whether `click @"x"` or `press @"x"` goes by the element (`press
    /// #N`): only a plain left click with nothing after the target.
    static func plainClick(_ line: String, raw: String, refs: [Ref]) -> Bool {
        guard ["click", "press", "tap"].contains(raw), refs.count == 1 else { return false }
        let s = Array(line.unicodeScalars)
        let tail = String(String.UnicodeScalarView(s[refs[0].range.upperBound...]))
        return tail.trimmingCharacters(in: .whitespaces).isEmpty
    }

    // MARK: checking what the parser made of it

    /// Refuses a parsed line whose coordinates or element numbers the model
    /// wrote itself: every point must be one the lookup produced, every
    /// `#N` one it put there.
    static func check(_ command: Command, points: [FramePoint], elements: Set<Int>) -> LiveLineError? {
        func own(_ x: Int, _ y: Int) -> Bool { points.contains(FramePoint(x: x, y: y)) }
        if let e = command.element, !elements.contains(e.number) { return .elementNumber }
        switch command {
        case .move(let x, let y), .click(let x, let y, _, _), .double(let x, let y), .scroll(let x, let y, _, _),
            .pointAt(let x, let y, _):
            return own(x, y) ? nil : .coordinates
        case .drag(let x1, let y1, let x2, let y2):
            return own(x1, y1) && own(x2, y2) ? nil : .coordinates
        case .inspect, .copy:
            return .coordinates
        case .draw(let d):
            if d.element != nil { return nil }
            let free =
                d.x == nil && d.y == nil && d.x1 == nil && d.y1 == nil && d.x2 == nil && d.y2 == nil
                && d.width == nil && d.height == nil && d.radius == nil && d.points == nil && d.moves == nil
            return free ? nil : .coordinates
        default:
            return nil
        }
    }
}

/// Why a line from the realtime model was not run. Messages are fixed
/// English for the model.
public enum LiveLineError: Error, Hashable, Sendable {
    case notACommand
    case rejected(String)
    case coordinates
    case elementNumber
    case needsElement
    case notFound(String)
    case unknownRef(String)
    case refGone(String)
    case captureHeld
    case noFrame
    case notAnAction
    case notADrawing
    case multiline

    public var message: String {
        switch self {
        case .notACommand: "not a command line"
        case .rejected(let why): "invalid line: \(why)"
        case .coordinates: "never write coordinates: name the target, as in click @\"Send button\", or use a find ref"
        case .elementNumber: "never write #N: name the target, as in click @\"Send button\", or use a find ref"
        case .needsElement:
            "that target was found only as a place on screen, not as an element: click it first, then type, or describe it differently"
        case .notFound(let d): "could not find \(LiveLines.quoted(d)) on screen"
        case .unknownRef(let r): "unknown ref \(r)"
        case .refGone(let r): "\(r) is no longer on screen; find it again"
        case .captureHeld: "screen capture is paused (a password field or a private app is on screen); nothing runs"
        case .noFrame: "no screen frame yet"
        case .notAnAction: "not an action: use the say, draw or task tool for that"
        case .notADrawing: "not a drawing line"
        case .multiline: "one command per item"
        }
    }

    init(_ f: ResolveFailure, _ description: String) {
        switch f {
        case .notFound: self = .notFound(description)
        case .captureHeld: self = .captureHeld
        case .noFrame: self = .noFrame
        }
    }
}

extension LiveLines {
    /// A description quoted for a reply, cut short.
    static func quoted(_ s: String) -> String {
        let short = s.count > 80 ? String(s.prefix(80)) + "…" : s
        return "\"\(short)\""
    }
}
