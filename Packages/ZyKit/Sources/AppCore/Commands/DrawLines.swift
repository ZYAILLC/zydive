// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// The grammar of drawing lines (`box`, `arrow`, `pen`, `answer`, ...): parsing,
/// the canonical line and the 0-1000 grid conversion, as Freefall's Python
/// `draw.py` reads them. Rendering and the drawing budget are not here.
enum DrawLines {
    static let shapes: Set<ScalarKey> = Set(DrawCommand.Shape.allCases.map { ScalarKey($0.rawValue) })
    static let aliases: [ScalarKey: String] = [
        ScalarKey("rect"): "box", ScalarKey("rectangle"): "box", ScalarKey("oval"): "ellipse",
        ScalarKey("polyline"): "stroke", ScalarKey("highlighter"): "marker", ScalarKey("badge"): "step",
        ScalarKey("eraser"): "erase", ScalarKey("callout"): "card",
    ]
    static let maxLabel = 120
    static let maxText = 120
    static let maxCard = 600
    static let maxAnswer = 4000
    static let maxStrokePoints = 48
    static let maxInkMoves = 64
    static let maxStep = 99
    static let maxWidth = 24
    static let minSpeed = 50
    static let maxSpeed = 4000
    static let colors = [
        "red", "orange", "yellow", "green", "mint", "teal", "cyan", "blue", "indigo", "purple", "pink", "brown", "gray",
        "white", "black",
    ]
    private static let colorKeys = Set(colors.map(ScalarKey.init))
    static let refusedIcons: Set<ScalarKey> = [ScalarKey("apple.logo"), ScalarKey("applelogo")]
    static let minAlpha = 0x40

    private static let labeled: Set<DrawCommand.Shape> = [.box, .highlight, .circle, .ellipse, .arrow, .step]
    private static let needsText: Set<DrawCommand.Shape> = [.label, .card, .text, .answer]
    private static let widths: Set<DrawCommand.Shape> = [
        .line, .arrow, .stroke, .pen, .marker, .box, .highlight, .circle, .ellipse,
    ]
    private static let icons: Set<DrawCommand.Shape> = [.label, .card, .step, .answer]
    private static let paced: Set<DrawCommand.Shape> = [.stroke, .pen, .marker]

    /// A drawing verb the model writes (`clear` included).
    static func isDrawVerb(_ v: Scalars) -> Bool {
        let k = ScalarKey(v)
        return shapes.contains(k) || k == ScalarKey("clear")
    }

    static func alias(_ v: Scalars) -> Scalars {
        aliases[ScalarKey(v)]?.scalars ?? v
    }

    private static func needs(_ shape: DrawCommand.Shape) -> String {
        switch shape {
        case .box: "box needs X Y W H or #N"
        case .highlight: "highlight needs X Y W H"
        case .ellipse: "ellipse needs X Y W H or #N"
        case .circle: "circle needs X Y R"
        case .line: "line needs X1 Y1 X2 Y2"
        case .arrow: "arrow needs X1 Y1 X2 Y2"
        case .label: "label needs X Y \"text\" or #N \"text\""
        case .card: "card needs X Y \"text\" or #N \"text\""
        case .text: "text needs X Y \"text\""
        case .stroke: "stroke needs 2-48 points: X1 Y1 X2 Y2 ..."
        case .pen: "pen needs X Y then moves DX DY"
        case .marker: "marker needs X Y then moves DX DY"
        case .step: "step needs K X Y or K #N"
        case .erase: "erase needs @id or X Y W H"
        case .answer: "answer needs \"text\" (answer \"...\", answer #N \"...\", answer X Y \"...\")"
        }
    }

    // MARK: secrets and links

    private static let secretVerbs: [Scalars] = [
        "enter", "type", "give", "send", "share", "tell", "provide", "paste", "input", "write", "reenter", "re-enter",
        "confirm", "submit", "say", "read out", "what's", "what is",
    ].map { $0.scalars }
    private static let secretNouns: [Scalars] = [
        "password", "passcode", "passphrase", "pin", "verification code", "security code", "one-time code",
        "one time code", "2fa code", "login code", "sms code", "authentication code",
    ].map { $0.scalars }

    /// The end of `word` matched case-insensitively (Python's IGNORECASE) at `i`.
    private static func matchFolded(_ word: Scalars, _ s: Scalars, at i: Int) -> Int? {
        guard i + word.count <= s.count else { return nil }
        for (k, p) in word.enumerated() where !Py.foldMatch(p, s[i + k]) { return nil }
        return i + word.count
    }

    /// Text that asks the user for a password or code (Freefall's
    /// `asks_for_secret`, case-insensitive): an asking verb, then within 30
    /// characters of the same sentence a password, PIN or one-time code.
    static func asksForSecret(_ s: Scalars) -> Bool {
        for i in 0..<s.count where Py.boundary(s, i) {
            for verb in secretVerbs {
                guard let j = matchFolded(verb, s, at: i), Py.boundary(s, j) else { continue }
                var p = j
                while p <= j + 30, p <= s.count {
                    if p > j, s[p - 1] == "." || s[p - 1] == "\n" { break }
                    if Py.boundary(s, p) {
                        for noun in secretNouns {
                            guard let e = matchFolded(noun, s, at: p) else { continue }
                            if Py.boundary(s, e) { return true }
                            if e < s.count, Py.foldMatch("s", s[e]), Py.boundary(s, e + 1) { return true }
                        }
                    }
                    p += 1
                }
            }
        }
        return false
    }

    /// Markdown links `[text](url)` and autolinks `<scheme:...>` become their
    /// plain text.
    static func stripLinks(_ text: Scalars) -> Scalars {
        // \[([^\]\n]*)\]\(([^)\n]*)\)
        var s: Scalars = []
        var i = 0
        while i < text.count {
            if text[i] == "[" {
                var j = i + 1
                while j < text.count, text[j] != "]", text[j] != "\n" { j += 1 }
                if j + 1 < text.count, text[j] == "]", text[j + 1] == "(" {
                    var k = j + 2
                    while k < text.count, text[k] != ")", text[k] != "\n" { k += 1 }
                    if k < text.count, text[k] == ")" {
                        s += text[(i + 1)..<j]
                        i = k + 1
                        continue
                    }
                }
            }
            s.append(text[i])
            i += 1
        }
        // <([a-zA-Z][a-zA-Z0-9+.-]*:[^>\s]*)>
        var out: Scalars = []
        i = 0
        while i < s.count {
            if s[i] == "<", i + 1 < s.count, Py.isASCIIAlpha(s[i + 1]) {
                var j = i + 2
                while j < s.count, Py.isASCIIAlpha(s[j]) || Py.isASCIIDigit(s[j]) || s[j] == "+" || s[j] == "."
                    || s[j] == "-"
                {
                    j += 1
                }
                if j < s.count, s[j] == ":" {
                    var k = j + 1
                    while k < s.count, s[k] != ">", !Py.isSpace(s[k]) { k += 1 }
                    if k < s.count, s[k] == ">" {
                        out += s[(i + 1)..<k]
                        i = k + 1
                        continue
                    }
                }
            }
            out.append(s[i])
            i += 1
        }
        return out
    }

    // MARK: parsing

    enum TokenError: Error { case unterminated }

    /// Split on spaces and commas outside quotes. A quote that never closes
    /// is an error.
    static func tokens(_ rest: Scalars) -> Result<[Scalars], TokenError> {
        var out: [Scalars] = []
        var i = 0
        while true {
            while i < rest.count, Py.isSpace(rest[i]) || rest[i] == "," { i += 1 }
            if i >= rest.count { return .success(out) }
            let start = i
            let q = rest[i]
            if q == "\"" || q == "'" {
                i += 1
                scan: while true {
                    guard i < rest.count else { return .failure(.unterminated) }
                    let c = rest[i]
                    if c == q {
                        i += 1
                        break scan
                    } else if c == "\\" {
                        guard i + 1 < rest.count, rest[i + 1] != "\n" else { return .failure(.unterminated) }
                        i += 2
                    } else {
                        i += 1
                    }
                }
            } else {
                while i < rest.count, !(Py.isSpace(rest[i]) || rest[i] == "," || rest[i] == "\"" || rest[i] == "'") {
                    i += 1
                }
            }
            out.append(Array(rest[start..<i]))
        }
    }

    private static func drawText(_ raw: Scalars, _ shape: DrawCommand.Shape) -> Result<Scalars, Rejection> {
        var t = LineGrammar.unquote(raw)
        let name = shape.rawValue
        if shape == .card || shape == .answer {
            let limit = shape == .card ? maxCard : maxAnswer
            t = Py.strip(t)
            if t.isEmpty { return .failure(Rejection("\(name) needs text")) }
            if t.count > limit { return .failure(Rejection("\(name) text longer than \(limit) chars")) }
            if t.contains(where: { !(Py.isPrintable($0) || $0 == "\n" || $0 == "\t") }) {
                return .failure(Rejection("\(name) text has control characters"))
            }
            t = stripLinks(t)
        } else {
            t = Py.squash(t)
            let limit = shape == .text ? maxText : maxLabel
            if needsText.contains(shape), t.isEmpty { return .failure(Rejection("\(name) needs text")) }
            if t.count > limit || !Py.isPrintable(t) {
                return .failure(Rejection("\(name) text must be 1-\(limit) printable chars on one line"))
            }
        }
        if asksForSecret(t) {
            return .failure(Rejection("\(name) text asks for a password or code: Freefall never asks for one on screen"))
        }
        return .success(t)
    }

    struct Rejection: Error {
        let reason: String
        init(_ reason: String) { self.reason = reason }
    }

    /// `[A-Za-z0-9_-]{1,24}`.
    private static func isID(_ s: Scalars) -> Bool {
        (1...24).contains(s.count) && s.allSatisfy { Py.isASCIIAlpha($0) || Py.isASCIIDigit($0) || $0 == "_" || $0 == "-" }
    }

    /// `#(?:[0-9a-fA-F]{6}|[0-9a-fA-F]{8})`.
    private static func isHexColor(_ s: Scalars) -> Bool {
        (s.count == 7 || s.count == 9) && s.first == "#" && s.dropFirst().allSatisfy(Py.isASCIIHex)
    }

    /// `[a-z0-9.]{1,48}`.
    private static func isIconName(_ s: Scalars) -> Bool {
        (1...48).contains(s.count) && s.allSatisfy { ($0.value >= 0x61 && $0.value <= 0x7A) || Py.isASCIIDigit($0) || $0 == "." }
    }

    /// `#(\d{1,6})` matched whole: the element number.
    private static func elementNumber(_ t: Scalars) -> Int? {
        guard t.first == "#", (2...7).contains(t.count), t.dropFirst().allSatisfy(Py.isDigit) else { return nil }
        return Py.int(t.dropFirst())
    }

    /// The options after the geometry and text: `@id`, `keep`, `straight`,
    /// colors, `icon=`, `width=`, `speed=`. Returns why one is refused, or nil.
    private static func options(_ shape: DrawCommand.Shape, _ opts: ArraySlice<Scalars>, into d: inout DrawCommand)
        -> Rejection?
    {
        let name = shape.rawValue
        for o in opts {
            let key: Scalars, value: Scalars, eq: Bool
            if let e = o.firstIndex(of: "=") {
                key = Py.lower(Array(o[..<e]))
                value = Array(o[(e + 1)...])
                eq = true
            } else {
                key = Py.lower(o)
                value = []
                eq = false
            }
            if o.first == "@" || (key == Scalars("id") && eq) {
                let id = o.first == "@" ? Array(o.dropFirst()) : value
                guard isID(id) else { return Rejection("bad id \(Py.repr(o)): 1-24 letters, digits, - or _") }
                d.id = id.string
            } else if key == Scalars("keep") && !eq {
                d.keep = true
            } else if key == Scalars("straight") && !eq && shape == .arrow {
                d.straight = true
            } else if ((key == Scalars("color") || key == Scalars("colour")) && eq)
                || (!eq && colorKeys.contains(ScalarKey(key)))
            {
                let c = eq ? value : key
                let lowered = Py.lower(c)
                if colorKeys.contains(ScalarKey(lowered)) {
                    d.color = lowered.string
                } else if isHexColor(c) {
                    if c.count == 9, let alpha = Int(c[7...].string, radix: 16), alpha < minAlpha {
                        return Rejection(
                            "color \(Py.repr(c)) is nearly invisible: alpha at least \(String(minAlpha, radix: 16))")
                    }
                    d.color = lowered.string
                } else {
                    return Rejection(
                        "unknown color \(Py.repr(c)): use a name (\(colors.prefix(6).joined(separator: ", "))...) or #RRGGBB")
                }
            } else if key == Scalars("icon") && eq && icons.contains(shape) {
                guard isIconName(value) else {
                    return Rejection("bad icon \(Py.repr(value)): an SF Symbol name like star.fill")
                }
                if refusedIcons.contains(ScalarKey(value)) {
                    return Rejection(
                        "icon \(Py.repr(value)) is not allowed: a drawing never wears the system's marks")
                }
                d.icon = value.string
            } else if key == Scalars("width") && eq && widths.contains(shape) {
                guard let w = LineGrammar.number(value), (1...maxWidth).contains(w) else {
                    return Rejection("width must be 1-\(maxWidth)")
                }
                d.lineWidth = w
            } else if key == Scalars("speed") && eq && paced.contains(shape) {
                let named: Int? =
                    switch Py.lower(value).string {
                    case "slow": 300
                    case "normal": 700
                    case "fast": 1600
                    default: nil
                    }
                guard let s = named ?? LineGrammar.number(value), (minSpeed...maxSpeed).contains(s) else {
                    return Rejection("speed must be slow, normal, fast or \(minSpeed)-\(maxSpeed)")
                }
                d.speed = s
            } else {
                return Rejection("unknown \(name) option \(Py.repr(o))")
            }
        }
        return nil
    }

    /// The number of options set on `d` (`@id`, `keep`, `straight`, color, icon, width, speed).
    private static func optionCount(_ d: DrawCommand) -> Int {
        [d.id != nil, d.keep, d.straight, d.color != nil, d.icon != nil, d.lineWidth != nil, d.speed != nil]
            .filter { $0 }.count
    }

    /// One drawing line, or nil for prose ("Label the field", "Step 1: open it").
    static func parse(
        verb: Scalars, verbWord: Scalars, rest: Scalars, raw: Scalars, bounds: Bounds, elements: ElementTable?
    ) -> Parsed? {
        let proseOK = LineGrammar.firstUpper(verbWord)
        func bad(_ reason: String) -> Parsed? { proseOK ? nil : .rejected(raw: raw, reason: reason) }
        if verb == Scalars("clear") {
            guard rest.isEmpty else { return nil }
            let line = Scalars("clear")
            return .command(.clearDrawings, raw: line, source: raw == line ? nil : raw)
        }
        guard let shape = DrawCommand.Shape(rawValue: verb.string) else { return nil }
        var toks: [Scalars]
        switch tokens(rest) {
        case .success(let t): toks = t
        case .failure: return bad("unterminated quoted string")
        }
        if shape == .answer, toks.first?.first == ":" {
            toks[0].removeFirst()
            if toks[0].isEmpty { toks.removeFirst() }
        }
        let first = toks.first ?? []
        var starts =
            !first.isEmpty
            && (LineGrammar.number(first) != nil || elementNumber(first) != nil || LineGrammar.quoted(first)
                || (shape == .erase && first.first == "@"))
        if shape == .answer, !toks.isEmpty, !starts, !proseOK {
            // `answer The menu is at the top` (lowercase verb): the rest is the text.
            var body = rest
            while body.first == ":" { body.removeFirst() }
            var quotedBody: Scalars = ["\""]
            for c in Py.strip(body) {
                if c == "\"" { quotedBody.append("\\") }
                quotedBody.append(c)
            }
            quotedBody.append("\"")
            toks = [quotedBody]
            starts = true
        }
        guard starts else { return nil }
        var d = DrawCommand(shape: shape)
        var i = 0
        var element: Int?
        var nums: [Int] = []
        if shape == .step {
            guard let k = LineGrammar.number(first) else { return bad(needs(.step)) }
            guard (1...maxStep).contains(k) else { return bad("step number must be 1-\(maxStep)") }
            d.stepNumber = k
            i = 1
        }
        if i < toks.count, let n = elementNumber(toks[i]) {
            guard shape.takesElement else { return bad("\(shape.rawValue) takes coordinates, not #N") }
            element = n
            i += 1
        } else {
            while i < toks.count, let v = LineGrammar.number(toks[i]) {
                nums.append(v)
                i += 1
            }
        }
        var text: Scalars?
        if i < toks.count, LineGrammar.quoted(toks[i]) {
            switch drawText(toks[i], shape) {
            case .success(let t): text = t
            case .failure(let e): return bad(e.reason)
            }
            if !labeled.contains(shape), !needsText.contains(shape) { return bad("\(shape.rawValue) takes no text") }
            i += 1
        }
        if let e = options(shape, toks[i...], into: &d) { return bad(e.reason) }
        if needsText.contains(shape), text == nil { return bad(needs(shape)) }
        let w = bounds.width, h = bounds.height
        let name = shape.rawValue
        if let element {
            guard let elements else { return bad("no element table this turn; use coordinates") }
            guard elements[element] != nil else { return bad("no element #\(element) in the table") }
            d.element = ElementRef(number: element, table: elements.id)
        } else {
            let n = nums.count
            switch shape {
            case .box, .highlight, .ellipse, .line, .arrow:
                if n != 4 { return bad(needs(shape)) }
            case .circle:
                if n != 3 { return bad(needs(shape)) }
            case .label, .card, .text:
                if n != 2 { return bad(needs(shape)) }
            case .step:
                if n != 2 { return bad(needs(.step)) }
            case .stroke:
                if n % 2 != 0 || !(4...(2 * maxStrokePoints)).contains(n) { return bad(needs(.stroke)) }
            case .pen, .marker:
                if n % 2 != 0 || !(4...(2 + 2 * maxInkMoves)).contains(n) {
                    return bad("\(name) needs X Y then 1-\(maxInkMoves) moves DX DY")
                }
            case .erase:
                if n == 0, d.id != nil, optionCount(d) == 1 {
                } else if n != 4 || optionCount(d) != 0 {
                    return bad(needs(.erase))
                }
            case .answer:
                if n != 0, n != 2 { return bad(needs(.answer)) }
            }
            if shape == .box || shape == .highlight || shape == .ellipse || (shape == .erase && n == 4) {
                let (x, y, bw, bh) = (nums[0], nums[1], nums[2], nums[3])
                if !bounds.contains(x, y) { return bad("\(name) corner \(x),\(y) outside screenshot") }
                if bw <= 0 || bh <= 0 { return bad("\(name) needs positive W H") }
                if let w, let h, x + bw > w || y + bh > h {
                    return bad("\(name) \(x),\(y) \(bw)x\(bh) runs outside screenshot")
                }
                (d.x, d.y, d.width, d.height) = (x, y, bw, bh)
            } else if shape == .circle {
                let (x, y, r) = (nums[0], nums[1], nums[2])
                if !bounds.contains(x, y) { return bad("circle centre \(x),\(y) outside screenshot") }
                if r <= 0 { return bad("circle needs a positive R") }
                if let w, let h, r > max(w, h) { return bad("circle R larger than the screenshot") }
                (d.x, d.y, d.radius) = (x, y, r)
            } else if shape == .line || shape == .arrow {
                let (x1, y1, x2, y2) = (nums[0], nums[1], nums[2], nums[3])
                if !(bounds.contains(x1, y1) && bounds.contains(x2, y2)) {
                    return bad("\(name) point outside screenshot")
                }
                if x1 == x2, y1 == y2 { return bad("\(name) needs two different points") }
                (d.x1, d.y1, d.x2, d.y2) = (x1, y1, x2, y2)
            } else if shape == .stroke {
                let pts = stride(from: 0, to: n, by: 2).map { DrawPoint(nums[$0], nums[$0 + 1]) }
                if !pts.allSatisfy({ bounds.contains($0.x, $0.y) }) { return bad("stroke point outside screenshot") }
                d.points = pts
            } else if shape == .pen || shape == .marker {
                let (x, y) = (nums[0], nums[1])
                let moves = stride(from: 2, to: n, by: 2).map { DrawPoint(nums[$0], nums[$0 + 1]) }
                if !bounds.contains(x, y) { return bad("\(name) start \(x),\(y) outside screenshot") }
                var (cx, cy) = (x, y)
                for m in moves {
                    cx += m.x
                    cy += m.y
                    if !bounds.contains(cx, cy) { return bad("\(name) runs outside screenshot at \(cx),\(cy)") }
                }
                (d.x, d.y, d.moves) = (x, y, moves)
            } else if n == 2 {
                let (x, y) = (nums[0], nums[1])
                if !bounds.contains(x, y) { return bad("\(name) \(x),\(y) outside screenshot") }
                (d.x, d.y) = (x, y)
            }
        }
        if let text {
            if needsText.contains(shape) { d.text = text.string } else { d.label = text.string }
        }
        let line = format(d)
        return .command(.draw(d), raw: line, source: line == raw ? nil : raw)
    }

    // MARK: canonical line

    /// The canonical text of a drawing line.
    static func format(_ d: DrawCommand) -> Scalars {
        var parts: [String] = [d.shape.rawValue]
        if d.shape == .step, let n = d.stepNumber { parts.append(String(n)) }
        func s(_ v: Int?) -> String { v.map { String($0) } ?? "" }
        if let e = d.element {
            parts.append("#\(e.number)")
        } else if [.box, .highlight, .ellipse, .erase].contains(d.shape), d.width != nil {
            parts += [s(d.x), s(d.y), s(d.width), s(d.height)]
        } else if d.shape == .circle {
            parts += [s(d.x), s(d.y), s(d.radius)]
        } else if d.shape == .line || d.shape == .arrow {
            parts += [s(d.x1), s(d.y1), s(d.x2), s(d.y2)]
        } else if d.shape == .stroke {
            for p in d.points ?? [] { parts += [String(p.x), String(p.y)] }
        } else if d.shape == .pen || d.shape == .marker {
            parts += [s(d.x), s(d.y)]
            for m in d.moves ?? [] { parts += [String(m.x), String(m.y)] }
        } else if d.x != nil {
            parts += [s(d.x), s(d.y)]
        }
        var out = parts.joined(separator: " ").scalars
        for t in [d.label, d.text] {
            if let t, !t.isEmpty { out += [" "] + LineGrammar.quote(t.scalars) }
        }
        var tail: [String] = []
        if let id = d.id { tail.append("@" + id) }
        if let c = d.color { tail.append("color=" + c) }
        if let i = d.icon { tail.append("icon=" + i) }
        if let w = d.lineWidth { tail.append("width=\(w)") }
        if let sp = d.speed { tail.append("speed=\(sp)") }
        if d.straight { tail.append("straight") }
        if d.keep { tail.append("keep") }
        for t in tail { out += [" "] + t.scalars }
        return out
    }

    // MARK: the 0-1000 grid

    /// A drawing written on the 0-1000 grid, in frame pixels. Element
    /// drawings carry no coordinates and stay as they are.
    static func toFrame(_ d: DrawCommand, raw: Scalars, source: Scalars?, width: Int, height: Int) -> Parsed {
        guard d.element == nil else { return .command(.draw(d), raw: raw, source: source) }
        var p = d
        let px = { (v: Int?) in v.map { Grid.toPixels($0, size: width) } }
        let py = { (v: Int?) in v.map { Grid.toPixels($0, size: height) } }
        if d.x != nil { (p.x, p.y) = (px(d.x), py(d.y)) }
        if d.x1 != nil { (p.x1, p.y1) = (px(d.x1), py(d.y1)) }
        if d.x2 != nil { (p.x2, p.y2) = (px(d.x2), py(d.y2)) }
        let written = source ?? raw
        if d.shape == .line || d.shape == .arrow, p.x1 == p.x2, p.y1 == p.y2 {
            return .rejected(raw: written, reason: "\(d.shape.rawValue) needs two different points in pixels")
        }
        if let w = d.width, let h = d.height {
            p.width = min(Grid.lengthToPixels(w, size: width), width - (p.x ?? 0))
            p.height = min(Grid.lengthToPixels(h, size: height), height - (p.y ?? 0))
        }
        if let r = d.radius {
            p.radius = Grid.lengthToPixels(r, size: Py.round(Double(width + height) / 2))
        }
        if let pts = d.points {
            p.points = pts.map { DrawPoint(Grid.toPixels($0.x, size: width), Grid.toPixels($0.y, size: height)) }
        }
        if let moves = d.moves {
            var (gx, gy) = (d.x ?? 0, d.y ?? 0)
            var (x, y) = (p.x ?? 0, p.y ?? 0)
            var out: [DrawPoint] = []
            for m in moves {
                gx += m.x
                gy += m.y
                let (nx, ny) = (Grid.toPixels(gx, size: width), Grid.toPixels(gy, size: height))
                out.append(DrawPoint(nx - x, ny - y))
                (x, y) = (nx, ny)
            }
            if !out.contains(where: { $0.x != 0 || $0.y != 0 }) {
                return .rejected(raw: written, reason: "\(d.shape.rawValue) needs a path longer than one pixel")
            }
            p.moves = out
        }
        return .command(.draw(p), raw: format(p), source: written)
    }
}
