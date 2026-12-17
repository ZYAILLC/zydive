// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// A parsed line before it gets its id and index.
enum Parsed {
    case command(Command, raw: Scalars, source: Scalars?)
    case rejected(raw: Scalars, reason: String)

    func result(index: Int) -> LineResult {
        switch self {
        case .command(let c, let raw, let source):
            .command(ParsedLine(command: c, canonical: raw.string, source: source?.string, index: index))
        case .rejected(let raw, let reason):
            .rejected(RejectedLine(raw: raw.string, reason: reason, index: index))
        }
    }
}

/// The screenshot a point must fall in. Without a size any non-negative
/// point is accepted.
struct Bounds {
    var width: Int?
    var height: Int?

    func contains(_ x: Int, _ y: Int) -> Bool {
        if let w = width, let h = height { return 0 <= x && x < w && 0 <= y && y < h }
        return x >= 0 && y >= 0
    }
}

/// The line grammar, line for line with Freefall's Python parser
/// (`commands.py` `parse_line`): the same command or rejection, the same
/// canonical line and the same reason text. Prose returns nil.
enum LineGrammar {
    static let verbs: Set<ScalarKey> = Set(
        ["move", "click", "double", "drag", "scroll", "type", "press", "hold", "release", "wait", "inspect", "say",
         "done", "task", "note", "point", "focus", "open", "ink", "copy"].map(ScalarKey.init))
    static let verbAliases: [ScalarKey: String] = [
        ScalarKey("doubleclick"): "double", ScalarKey("double_click"): "double", ScalarKey("dblclick"): "double",
        ScalarKey("rightclick"): "click", ScalarKey("right_click"): "click", ScalarKey("mouse_move"): "move",
        ScalarKey("hover"): "move", ScalarKey("key"): "press", ScalarKey("hotkey"): "press",
        ScalarKey("keypress"): "press", ScalarKey("sleep"): "wait", ScalarKey("finish"): "done",
        ScalarKey("write"): "type",
    ]
    static let stringVerbs: Set<String> = ["type", "say", "done", "note", "point", "open"]

    static let maxWaitMilliseconds = 10_000
    static let minCopyPixels = 8
    static let maxTypeChars = 2_000
    static let maxPointChars = 200
    static let maxOpenChars = 200
    static let maxLabelChars = 120
    static let maxElementID = 100_000
    static let grid = 1000

    /// Every verb the grammar knows, drawing verbs included.
    static func isVerb(_ v: Scalars) -> Bool { verbs.contains(ScalarKey(v)) || DrawLines.isDrawVerb(v) }

    static func alias(_ v: Scalars) -> Scalars {
        if let a = verbAliases[ScalarKey(v)] { return a.scalars }
        return DrawLines.alias(v)
    }

    // MARK: quoting

    /// Double-quoted, with the escapes `unquote` reads.
    static func quote(_ text: Scalars) -> Scalars {
        var out: Scalars = ["\""]
        for c in text {
            switch c {
            case "\\": out += ["\\", "\\"]
            case "\"": out += ["\\", "\""]
            case "\n": out += ["\\", "n"]
            case "\t": out += ["\\", "t"]
            default: out.append(c)
            }
        }
        out.append("\"")
        return out
    }

    static func quoted<C: Collection>(_ s: C) -> Bool where C.Element == Unicode.Scalar, C.Index == Int {
        guard s.count >= 2, let f = s.first, f == "\"" || f == "'" else { return false }
        return s[s.endIndex - 1] == f
    }

    /// Strip, then drop matching quotes and read the escapes.
    static func unquote(_ text: Scalars) -> Scalars {
        let s = Py.strip(text)
        guard quoted(s) else { return s }
        let inner = s[1..<(s.count - 1)]
        var out: Scalars = []
        out.reserveCapacity(inner.count)
        var i = inner.startIndex
        while i < inner.endIndex {
            let ch = inner[i]
            if ch == "\\", i + 1 < inner.endIndex {
                switch inner[i + 1] {
                case "n": out.append("\n")
                case "t": out.append("\t")
                case "\"": out.append("\"")
                case "'": out.append("'")
                case "\\": out.append("\\")
                default:
                    out.append("\\")
                    out.append(inner[i + 1])
                }
                i += 2
                continue
            }
            out.append(ch)
            i += 1
        }
        return out
    }

    /// True when `text` opens a quote that never closes (a cut-off line).
    static func unterminatedQuote(_ text: Scalars) -> Bool {
        let s = Py.strip(text)
        guard let q = s.first, q == "\"" || q == "'" else { return false }
        var i = 1
        while i < s.count {
            if s[i] == "\\" {
                i += 2
                continue
            }
            if s[i] == q { return false }
            i += 1
        }
        return true
    }

    // MARK: cleanup

    /// Smart quotes, then one bullet / `1.` / backtick prefix, trailing
    /// backticks, and `click(10, 20)` -> `click 10, 20`.
    static func clean(_ line: Scalars) -> Scalars {
        var s = line.map { c -> Unicode.Scalar in
            switch c.value {
            case 0x201C, 0x201D, 0x201E: "\""
            case 0x2018, 0x2019: "'"
            default: c
            }
        }
        s = Py.strip(s)
        s.removeFirst(prefixLength(s))
        while s.last == "`" { s.removeLast() }
        s = Py.strip(s)
        return callForm(s) ?? s
    }

    /// Length of `^\s*(?:[-*•>]+\s*|\d+[.)]\s+|`+)?` on stripped text.
    private static func prefixLength(_ s: Scalars) -> Int {
        guard let first = s.first else { return 0 }
        func isBullet(_ c: Unicode.Scalar) -> Bool { c == "-" || c == "*" || c == "\u{2022}" || c == ">" }
        if isBullet(first) {
            var i = 0
            while i < s.count, isBullet(s[i]) { i += 1 }
            while i < s.count, Py.isSpace(s[i]) { i += 1 }
            return i
        }
        if Py.isDigit(first) {
            var i = 0
            while i < s.count, Py.isDigit(s[i]) { i += 1 }
            if i < s.count, s[i] == "." || s[i] == ")" {
                var j = i + 1
                while j < s.count, Py.isSpace(s[j]) { j += 1 }
                if j > i + 1 { return j }
            }
            return 0
        }
        if first == "`" {
            var i = 0
            while i < s.count, s[i] == "`" { i += 1 }
            return i
        }
        return 0
    }

    /// `^([A-Za-z_]+)\((.*)\)\s*;?$` -> `\1 \2`, on stripped text.
    private static func callForm(_ s: Scalars) -> Scalars? {
        var l = 0
        while l < s.count, Py.isASCIIAlpha(s[l]) || s[l] == "_" { l += 1 }
        guard l > 0, l < s.count, s[l] == "(" else { return nil }
        var p = s.count - 1
        if s[p] == ";" {
            p -= 1
            while p > l, Py.isSpace(s[p]) { p -= 1 }
        }
        guard p > l, s[p] == ")" else { return nil }
        let inner = s[(l + 1)..<p]
        guard !inner.contains("\n") else { return nil }
        return Array(s[0..<l]) + [" "] + Array(inner)
    }

    // MARK: numbers and labels

    /// A number token: `float()` then `round()`, within a 32-bit int, or nil.
    static func number<C: Collection>(_ t: C) -> Int? where C.Element == Unicode.Scalar {
        let s = Array(t)
        guard Py.numberEnd(s, from: 0) == s.count, let v = Py.float(s) else { return nil }
        guard v >= -2_147_483_648, v <= 2_147_483_647 else { return nil }
        return Py.round(v)
    }

    static func numbers(_ tokens: [Scalars], _ n: Int) -> [Int]? {
        guard tokens.count >= n else { return nil }
        var out: [Int] = []
        for t in tokens.prefix(n) {
            guard let v = number(t) else { return nil }
            out.append(v)
        }
        return out
    }

    static func startsWithNumber(_ s: Scalars) -> Bool { Py.numberEnd(s, from: 0) != nil }

    /// An optional quoted label after a point: empty when absent, nil when
    /// the tail is not one short quoted string.
    static func label(_ tail: Scalars) -> Scalars? {
        var t = Py.strip(tail)
        if t.first == ":" { t = Py.strip(t.dropFirst()) }
        if t.isEmpty { return [] }
        guard quoted(t) else { return nil }
        let text = Py.squash(unquote(t))
        guard text.count <= maxLabelChars, Py.isPrintable(text) else { return nil }
        return text
    }

    /// The element's visible name: title, label, placeholder, help, then id.
    static func elementName(_ el: UIElementInfo) -> Scalars {
        for name in [el.title, el.label, el.placeholder, el.help, el.identifier] {
            if let name {
                let v = Py.strip(name.scalars)
                if !v.isEmpty { return v }
            }
        }
        return []
    }

    static func firstUpper(_ word: Scalars) -> Bool { word.first.map(Py.isASCIIUpper) ?? false }

    /// `[\s,]+` split, without empty parts.
    static func tokens(_ s: Scalars) -> [Scalars] {
        s.split(whereSeparator: { Py.isSpace($0) || $0 == "," }).map { Array($0) }
    }

    /// `([A-Za-z_]+)\b(.*)$` matched at the start: the word and the rest.
    static func verbMatch(_ s: Scalars) -> (word: Scalars, rest: Scalars)? {
        var e = 0
        while e < s.count, Py.isASCIIAlpha(s[e]) || s[e] == "_" { e += 1 }
        guard e > 0, !(e < s.count && Py.isWord(s[e])) else { return nil }
        var rest = Array(s[e...])
        if let nl = rest.firstIndex(of: "\n") {
            // `$` matches only at the end or before a final line feed.
            guard nl == rest.count - 1 else { return nil }
            rest.removeLast()
        }
        return (Array(s[0..<e]), rest)
    }

    // MARK: element lines

    /// `#(\d{1,6})\b(.*)$` (DOTALL) at the start: the number's digits and the rest.
    static func elementMatch(_ rest: Scalars) -> (digits: Scalars, tail: Scalars)? {
        guard rest.first == "#" else { return nil }
        var e = 1
        while e < rest.count, Py.isDigit(rest[e]) { e += 1 }
        let n = e - 1
        guard n >= 1, n <= 6, !(e < rest.count && Py.isWord(rest[e])) else { return nil }
        // DOTALL `.*` takes everything up to the end.
        return (Array(rest[1..<e]), Array(rest[e...]))
    }

    private static func elementLine(
        verb: String, verbRaw: Scalars, verbWord: Scalars, rest: Scalars, raw: Scalars, elements: ElementTable?
    ) -> Parsed? {
        func bad(_ reason: String) -> Parsed { .rejected(raw: raw, reason: reason) }
        guard let m = elementMatch(rest) else {
            return firstUpper(verbWord) ? nil : bad("\(verb) needs #N (an element id from the table)")
        }
        guard let n = Py.int(m.digits) else { return nil }
        let tail = Py.strip(m.tail)
        guard (1...maxElementID).contains(n) else { return bad("no element #\(n) in the table") }
        enum Kind { case point, press, focus, type }
        var kind: Kind
        var pointLabel: Scalars = []
        var typed: Scalars = []
        switch verb {
        case "point":
            guard let l = label(tail) else {
                return bad("point #N takes an optional quoted label: point #N \"label\"")
            }
            pointLabel = l
            kind = .point
        case "press", "click":
            let right = verbRaw == Scalars("rightclick") || verbRaw == Scalars("right_click")
            if right || !tail.isEmpty {
                return bad("press #N takes no options; use coordinates for right or multiple clicks")
            }
            kind = .press
        case "focus":
            if !tail.isEmpty { return bad("focus #N takes no options") }
            kind = .focus
        default:
            var t = tail
            if t.first == ":" { t = Py.strip(t.dropFirst()) }
            guard quoted(t) else { return bad("type #N needs quoted text: type #N \"text\"") }
            let text = unquote(t)
            if text.isEmpty { return bad("type needs text") }
            if text.count > maxTypeChars { return bad("type text longer than \(maxTypeChars) chars") }
            typed = text
            kind = .type
        }
        guard let elements else { return bad("no element table this turn; use coordinates") }
        guard let el = elements[n] else { return bad("no element #\(n) in the table") }
        if kind == .press || kind == .type, !el.enabled { return bad("element #\(n) is disabled") }
        let ref = ElementRef(number: n, table: elements.id)
        let command: Command
        var line: Scalars
        switch kind {
        case .point:
            let shown = pointLabel.isEmpty ? Array(elementName(el).prefix(maxLabelChars)) : pointLabel
            command = .pointElement(ref, label: shown.string)
            line = "point #\(n)".scalars
            if !pointLabel.isEmpty { line += [" "] + quote(pointLabel) }
        case .type:
            command = .typeElement(ref, text: typed.string)
            line = "type #\(n) ".scalars + quote(typed)
        case .press:
            command = .pressElement(ref)
            line = "press #\(n)".scalars
        case .focus:
            command = .focusElement(ref)
            line = "focus #\(n)".scalars
        }
        return .command(command, raw: line, source: raw == line ? nil : raw)
    }

    // MARK: the line

    /// One line: nil for blank lines and prose.
    static func parse(_ line: Scalars, bounds: Bounds, elements: ElementTable?) -> Parsed? {
        let s = clean(line)
        if s.isEmpty || s.first == "#" || (s.count >= 2 && s[0] == "/" && s[1] == "/") { return nil }
        guard let m = verbMatch(s) else { return nil }
        let verbWord = m.word
        let verbRaw = verbWord.map { Py.isASCIIUpper($0) ? Unicode.Scalar($0.value + 0x20)! : $0 }
        var verbScalars = alias(verbRaw)
        var rest = Py.strip(m.rest)
        guard isVerb(verbScalars) else { return nil }
        let raw = s
        func bad(_ reason: String) -> Parsed { .rejected(raw: raw, reason: reason) }
        func ok(_ c: Command) -> Parsed { .command(c, raw: raw, source: nil) }

        if verbScalars == Scalars("ink") {
            let sub = verbMatch(rest)
            let subVerb = sub.map { DrawLines.alias(Py.lower($0.word)) } ?? []
            guard let sub, DrawLines.isDrawVerb(subVerb) else {
                return firstUpper(verbWord) ? nil : bad("ink needs a shape: box, circle, arrow, line, pen, clear...")
            }
            verbScalars = subVerb
            rest = Py.strip(sub.rest)
        }
        let verb = verbScalars.string

        if verb == "focus" || (["press", "click", "type", "point"].contains(verb) && rest.first == "#") {
            return elementLine(verb: verb, verbRaw: verbRaw, verbWord: verbWord, rest: rest, raw: raw, elements: elements)
        }

        if verb == "point", startsWithNumber(rest) {
            guard let pm = pointMatch(rest), let xy = numbers([pm.x, pm.y], 2) else {
                return bad("point needs X Y: point X Y \"label\"")
            }
            if !bounds.contains(xy[0], xy[1]) { return bad("point \(xy[0]),\(xy[1]) outside screenshot") }
            guard let l = label(pm.tail) else {
                return bad("point X Y takes an optional quoted label: point X Y \"label\"")
            }
            return ok(.pointAt(x: xy[0], y: xy[1], label: l.string))
        }

        if DrawLines.isDrawVerb(verbScalars) {
            return DrawLines.parse(
                verb: verbScalars, verbWord: verbWord, rest: rest, raw: raw, bounds: bounds, elements: elements)
        }

        if stringVerbs.contains(verb) {
            let isQuoted = quoted(rest)
            if !isQuoted, firstUpper(verbWord) { return nil }  // "Type the query into..." is prose
            if rest.first == ":" { rest = Py.strip(rest.dropFirst()) }
            if unterminatedQuote(rest) { return bad("unterminated quoted string") }
            let t = unquote(rest)
            switch verb {
            case "type":
                if t.isEmpty { return bad("type needs text") }
                if t.count > maxTypeChars { return bad("type text longer than \(maxTypeChars) chars") }
                return ok(.type(t.string))
            case "point":
                guard !Py.strip(t).isEmpty, t.count <= maxPointChars, Py.isPrintable(t) else {
                    return bad("point needs one short instruction (1-\(maxPointChars) printable chars)")
                }
                return ok(.pointText(t.string))
            case "open":
                guard !Py.strip(t).isEmpty, t.count <= maxOpenChars, Py.isPrintable(t) else {
                    return bad("open needs an app, folder or link (1-\(maxOpenChars) printable chars)")
                }
                if let error = LinkCheck.error(t) { return bad(error) }
                return ok(.open(t.string))
            case "say": return ok(.say(t.string))
            case "done": return ok(.done(t.string))
            default: return ok(.note(t.string))
            }
        }

        let tokens = tokens(rest)
        let firstIsNumber = tokens.first.map(startsWithNumber) ?? false

        switch verb {
        case "move", "double":
            guard let xy = numbers(tokens, 2) else { return firstIsNumber ? bad("\(verb) needs X Y") : nil }
            if !bounds.contains(xy[0], xy[1]) { return bad("point \(xy[0]),\(xy[1]) outside screenshot") }
            return ok(verb == "move" ? .move(x: xy[0], y: xy[1]) : .double(x: xy[0], y: xy[1]))
        case "click":
            guard let xy = numbers(tokens, 2) else { return firstIsNumber ? bad("click needs X Y") : nil }
            if !bounds.contains(xy[0], xy[1]) { return bad("point \(xy[0]),\(xy[1]) outside screenshot") }
            var button: MouseButton =
                verbRaw == Scalars("rightclick") || verbRaw == Scalars("right_click") ? .right : .left
            var count = 1
            for t in tokens.dropFirst(2) {
                let tl = Py.lower(t)
                if let b = MouseButton(rawValue: tl.string), tl.allSatisfy({ $0.value < 0x80 }) {
                    button = b
                } else if tl.count == 2, tl[0] == "x", tl[1].value >= 0x31, tl[1].value <= 0x33 {
                    count = Int(tl[1].value - 0x30)
                } else {
                    return bad("unknown click option \(Py.repr(t))")
                }
            }
            if !(1...3).contains(count) { return bad("click count must be 1-3") }
            return ok(.click(x: xy[0], y: xy[1], button: button, count: count))
        case "drag":
            guard let v = numbers(tokens, 4) else { return bad("drag needs X1 Y1 X2 Y2") }
            if !(bounds.contains(v[0], v[1]) && bounds.contains(v[2], v[3])) {
                return bad("drag point outside screenshot")
            }
            return ok(.drag(x1: v[0], y1: v[1], x2: v[2], y2: v[3]))
        case "scroll":
            guard let v = numbers(tokens, 4) else { return bad("scroll needs X Y DX DY") }
            if !bounds.contains(v[0], v[1]) { return bad("scroll point outside screenshot") }
            return ok(.scroll(x: v[0], y: v[1], dx: v[2], dy: v[3]))
        case "inspect":
            guard let v = numbers(tokens, 4) else { return bad("inspect needs X Y W H") }
            if v[2] <= 0 || v[3] <= 0 { return bad("inspect needs positive W H") }
            return ok(.inspect(x: v[0], y: v[1], width: v[2], height: v[3]))
        case "copy":
            guard let v = numbers(tokens, 4) else { return bad("copy needs X Y W H") }
            if v[2] < minCopyPixels || v[3] < minCopyPixels {
                return bad("copy needs W and H of at least \(minCopyPixels)")
            }
            if !bounds.contains(v[0], v[1]) { return bad("copy region starts outside screenshot") }
            return ok(.copy(x: v[0], y: v[1], width: v[2], height: v[3]))
        case "press":
            guard let first = tokens.first else { return bad("press needs KEY[+KEY]") }
            let combo = rest.contains("+") ? Keys.parseCombo(rest.filter { $0 != " " }) : Keys.parseCombo(first)
            guard let keys = combo else { return bad("unknown key in \(Py.repr(rest))") }
            return ok(.press(keys: keys.map(\.string)))
        case "hold", "release":
            guard let first = tokens.first else { return bad("\(verb) needs KEY") }
            if Py.lower(first) == Scalars("mouse") {
                let name = tokens.count > 1 ? Py.lower(tokens[1]) : Scalars("left")
                guard name.allSatisfy({ $0.value < 0x80 }), let button = MouseButton(rawValue: name.string) else {
                    return bad("unknown mouse button \(Py.repr(tokens[1]))")
                }
                return ok(verb == "hold" ? .holdMouse(button) : .releaseMouse(button))
            }
            if let key = Keys.normalize(first) {
                return ok(verb == "hold" ? .hold(key: key.string) : .release(key: key.string))
            }
            if verb == "release", Py.lower(first) == Scalars("all") { return ok(.releaseAll) }
            return bad("unknown key \(Py.repr(first))")
        case "wait":
            guard let v = numbers(tokens, 1) else { return bad("wait needs MS") }
            if !(0...maxWaitMilliseconds).contains(v[0]) { return bad("wait must be 0-\(maxWaitMilliseconds) ms") }
            return ok(.wait(milliseconds: v[0]))
        case "task":
            let sub: Scalars, tail: Scalars
            if let sp = rest.firstIndex(of: " ") {
                sub = Array(rest[..<sp])
                tail = Array(rest[(sp + 1)...])
            } else {
                sub = rest
                tail = []
            }
            let op = Py.lower(sub)
            if op == Scalars("add") {
                if unterminatedQuote(tail) { return bad("unterminated quoted string") }
                let t = unquote(tail)
                if t.isEmpty { return bad("task add needs text") }
                return ok(.task(.add(t.string)))
            }
            if op == Scalars("activate") || op == Scalars("done") {
                var tid = Py.strip(tail)
                while tid.first == "\"" { tid.removeFirst() }
                while tid.last == "\"" { tid.removeLast() }
                guard (1...18).contains(tid.count), tid.allSatisfy(Py.isASCIIDigit), let id = Int(tid.string) else {
                    return bad("task \(op.string) needs a numeric ID")
                }
                return ok(.task(op == Scalars("done") ? .done(id) : .activate(id)))
            }
            return bad("task needs add|activate|done")
        default:
            return nil
        }
    }

    /// `(NUM)[\s,]+(NUM)(.*)$` (DOTALL) at the start.
    private static func pointMatch(_ s: Scalars) -> (x: Scalars, y: Scalars, tail: Scalars)? {
        guard let e1 = Py.numberEnd(s, from: 0) else { return nil }
        var i = e1
        while i < s.count, Py.isSpace(s[i]) || s[i] == "," { i += 1 }
        guard i > e1, let e2 = Py.numberEnd(s, from: i) else { return nil }
        return (Array(s[0..<e1]), Array(s[i..<e2]), Array(s[e2...]))
    }
}
