// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// Hard deny rules on typed text: dangerous shell text, read the way a shell
/// reads it. A port of Freefall's Python rules (`DENY_TEXT`,
/// `normalize_for_deny` and the `$'...'` readings), answer for answer: the
/// parity tests compare every text of Freefall's data with Python's verdict
/// and normalized form.
///
/// Offsets are Unicode scalar offsets throughout (Python's `str` indexes).
enum ShellText {
    // MARK: patterns

    // Running a script straight from the network, however it is spelled:
    // piped into a shell (`curl x | sh`, behind wrappers such as `env -i`,
    // `xargs`, `nohup`, `(sh)`, `$SHELL`) or into an interpreter reading its
    // program from stdin (`| python3 -`), through output process substitution
    // (`curl x > >(sh)`), or handed to a shell, eval or source through
    // $(...), `...`, <(...) or =(...) wherever the fetch sits inside it.
    // The possessive quantifiers keep each search linear on adversarial
    // input (see the backtracking tests).
    static let shell = #"(?:(?:ba|z|da|k|a|c|tc|mk|ya)?sh|fish)\b"#
    static let fetch = #"\b(?:curl|wget)\b"#
    static let interp = #"(?:python[0-9.]*|perl[0-9.]*|ruby|node(?:js)?|php[0-9.]*|osascript)\b"#
    static let ps = #"(?:pwsh|powershell)(?:\.exe)?\b"#
    static let stdin = #"(?:-|/dev/stdin|/dev/fd/0|/proc/self/fd/0)(?=\s|$|[;&|)])"#
    static let end = #"(?=\s*+(?:[;&|)#\r\n]|[0-9]*+>(?!=)|$))"#
    static let stdinInterp =
        #"\#(interp)(?:\s++(?:-(?![a-z0-9]*[cemrp])[a-z0-9]++|--(?!eval|print|command)[\w-]++))*+"#
        + #"(?:(?:\s++--)?\s++\#(stdin)|\#(end))"#
        + #"|\#(ps)(?:\s++-(?!(?:c|command|commandwithargs|cwa|e|ec|encodedcommand|f|file)\b)\w++"#
        + #"(?:\s++(?!-)[^\s;&|()<>]++)?)*+"#
        + #"(?:\s++(?:-(?:c|command|f|file)\s++)?\#(stdin)|\#(end))"#
    // Programs that run the command after them.
    static let wrap =
        #"(?:env|command|exec|nohup|xargs|busybox|nice|setsid|time|stdbuf|timeout|sudo|doas|"#
        + #"caffeinate|unbuffer|arch|ionice|chrt|flock)"#
    static let pipe = #"(?<!\|)(?<!\|\s)\|(?!\|)&?"#
    static let path = #"[^\s|;&()<>`]*/"#
    static let target =
        #"(?:[({]\s*+)*+"#
        + #"(?:(?:(?:\#(path))?\#(wrap)\b[^|;&()\r\n]*?\s)?"#
        + #"(?:(?:\#(path))?\#(shell)|[\"']?\$\{?SHELL\b"#
        + #"|(?:source|\.)\s++(?:/dev/stdin|/dev/fd/0|/proc/self/fd/0|-)(?=\s|$|[;&|)])"#
        + #"|\"[^\"\r\n]*/\#(shell)\"|'[^'\r\n]*/\#(shell)'"#
        + #"|(?:`|\$\()[^`)|;&\r\n]*?\b\#(shell))"#
        + #"|(?:(?:\#(path))?\#(wrap)\b(?:\s++(?:-[^\s]++|[0-9.]++|(?!-)[^\s/|;&()]*+/[^\s]*+))*\s++)?"#
        + #"(?:\#(path))?[\w.-]*+(?:[?*]|\[[^\]\s/]++\])[\w.?*\[\]-]*+(?=\s|$|[;&|)]))"#
    static let interpTarget =
        #"(?:[({]\s*+)*+"#
        + #"(?:(?:\#(path))?\#(wrap)\b[^|;&()\r\n]*?\s)?(?:\#(path))?(?:\#(stdinInterp))"#
    static let open = #"(?:\$\(|<\(|(?<![\w\]])=\(|`)"#
    static let starter = #"(?:\b\#(shell)|\beval\b|\bsource\b|(?:^|(?<=[\s;&|(]))\.(?=\s))"#
    static let interpRuns = #"(?<!-)\b(?:\#(interp)|\#(ps))(?:\s++-[\w-]++)*+\s++[\"']?\#(open)[^)`]*?\#(fetch)"#
    static let between =
        #"(?:(?!\#(open)|\#(starter))[^;&|\r\n]"#
        + #"|(?:\$\(|<\(|(?<![\w\]])=\()[^)]*+\)|`[^`]*+`)*?"#
    /// `DENY_TEXT` (`re.I | re.M`) as its alternatives, each with the words
    /// it cannot match without (any one of them, compared with Python's
    /// case folding). `A|B` matches somewhere exactly when `A` or `B` does,
    /// so searching the alternatives one by one, and skipping those whose
    /// word is missing, gives Python's answer; ICU then finds each one's
    /// start much faster than the whole pattern's.
    static let denyAlternatives: [(pattern: String, needs: [String])] = [
        (#"rm\s+-[a-z]*r[a-z]*f"#, ["rm"]),
        (#"rm\s+-[a-z]*f[a-z]*r"#, ["rm"]),
        (#"\bsudo\b"#, ["sudo"]),
        (#"\bmkfs\b"#, ["mkfs"]),
        (#"\bdd\s+if="#, ["dd"]),
        (#":\(\)\s*\{"#, [":("]),
        (#"\#(fetch)(?:(?!\#(fetch))[^\r\n])*?(?:\#(pipe)|>\()\s*+\#(target)"#, ["curl", "wget"]),
        (#"\#(starter)\#(between)\#(open)[^)`]*?\#(fetch)"#, ["curl", "wget"]),
        (#"\#(fetch)\s++[^|\s](?:(?!\#(fetch))[^\r\n])*?(?:\#(pipe)|>\()\s*+\#(interpTarget)"#, ["curl", "wget"]),
        (interpRuns, ["curl", "wget"]),
        (#"\bdiskutil\s+erase"#, ["diskutil"]),
        (#"csrutil\s+disable"#, ["csrutil"]),
    ]
    /// `DENY_TEXT` as Python compiles it: the alternatives in one group.
    static let denyPattern = "(" + denyAlternatives.map(\.pattern).joined(separator: "|") + ")"

    struct DenyCheck: Sendable {
        let regex: PyRegex
        /// Bits of `denyWords`: the check runs when one of them is in the text.
        let needs: UInt16
    }

    /// Every word an alternative needs, in one list.
    static let denyWords: [[UInt32]] = Array(Set(denyAlternatives.flatMap(\.needs))).sorted().map {
        $0.unicodeScalars.map(\.value)
    }

    static let denyChecks: [DenyCheck] = denyAlternatives.map { alt in
        let bits = alt.needs.reduce(UInt16(0)) { mask, word in
            mask | 1 << UInt16(denyWords.firstIndex(of: word.unicodeScalars.map(\.value))!)
        }
        return DenyCheck(regex: PyRegex(alt.pattern, [.ignoreCase, .multiline]), needs: bits)
    }

    /// A character as Python's IGNORECASE compares it with an ASCII letter:
    /// letters lowercased, and the Kelvin sign, the long s, `İ` and `ı` as
    /// the ASCII letters they match.
    @inline(__always)
    static func foldedForWords(_ c: Unicode.Scalar) -> UInt32 {
        switch c.value {
        case 0x41...0x5A: c.value + 0x20
        case 0x212A: 0x6B
        case 0x17F: 0x73
        case 0x130, 0x131: 0x69
        default: c.value
        }
    }

    /// Which of `denyWords` the text holds, as bits. One pass.
    static func wordsIn(_ text: Scalars) -> UInt16 {
        let words = denyWords
        let n = text.count
        var found: UInt16 = 0
        var i = 0
        while i < n {
            let c = foldedForWords(text[i])
            var k = 0
            while k < words.count {
                let w = words[k]
                if w[0] == c, i + w.count <= n {
                    var j = 1
                    while j < w.count, foldedForWords(text[i + j]) == w[j] { j += 1 }
                    if j == w.count { found |= 1 << UInt16(k) }
                }
                k += 1
            }
            i += 1
        }
        return found
    }

    /// Whether a search's outcome denies: a match, or a search that ran out
    /// of time (fails closed).
    static func denies(_ outcome: PyRegex.Outcome) -> Bool { outcome != .noMatch }

    /// `DENY_TEXT.search(text)`, failing closed.
    static func denies(_ text: Scalars) -> Bool {
        let words = wordsIn(text)
        for check in denyChecks where check.needs & words != 0 {
            if denies(check.regex.search(text)) { return true }
        }
        return false
    }

    // MARK: characters

    /// Characters that type as Return: line feed and carriage return, Enter
    /// (U+0003), vertical tab, form feed, the file/group/record separators,
    /// next line, and the Unicode line and paragraph separators.
    static let lineBreaks: Set<Unicode.Scalar> = [
        "\n", "\r", "\u{03}", "\u{0B}", "\u{0C}", "\u{1C}", "\u{1D}", "\u{1E}", "\u{85}", "\u{2028}", "\u{2029}",
    ]
    /// The same set inside a Python pattern's character class.
    static let breaksClass = #"\n\r\x03\x0b\x0c\x1c\x1d\x1e\x85  "#

    @inline(__always)
    static func isBreak(_ c: Unicode.Scalar) -> Bool {
        let v = c.value
        return v < 0x20 ? (v == 0x0A || v == 0x0D || v == 0x03 || v == 0x0B || v == 0x0C || (v >= 0x1C && v <= 0x1E))
            : (v == 0x85 || v == 0x2028 || v == 0x2029)
    }

    static func hasLineBreak<C: Collection>(_ s: C) -> Bool where C.Element == Unicode.Scalar {
        s.contains(where: isBreak)
    }

    /// `[\w./-]`: what bash keeps of a decoded escape inside a word.
    @inline(__always)
    static func keepsInWord(_ c: Unicode.Scalar) -> Bool {
        Py.isWord(c) || c == "." || c == "/" || c == "-"
    }

    static func startsWith(_ s: Scalars, _ prefix: String, at i: Int) -> Bool {
        var j = i
        for c in prefix.unicodeScalars {
            guard j < s.count, s[j] == c else { return false }
            j += 1
        }
        return true
    }

    // MARK: $'...' (ANSI-C quoting)

    enum Escape {
        case code(UInt32)
        case text(Scalars)
    }

    private static func digits(_ s: Scalars, _ i: Int, _ ok: (Unicode.Scalar) -> Bool, _ most: Int) -> Int {
        var j = i
        while j < s.count, j - i < most, ok(s[j]) { j += 1 }
        return j
    }

    private static func isOctal(_ c: Unicode.Scalar) -> Bool { c.value >= 0x30 && c.value <= 0x37 }

    private static func number(_ s: ArraySlice<Unicode.Scalar>, radix: UInt32) -> UInt32 {
        s.reduce(0) { $0 &* radix &+ UInt32(Int(String($1), radix: Int(radix))!) }
    }

    /// The escape at `body[i]` (a backslash) in the body of a `$'...'`: its
    /// code point, or the text bash keeps as written, and where it ends. Up
    /// to 2 hex digits after `\x`, 4 after `\u`, 8 after `\U`, 3 octal digits
    /// (low 8 bits: `\563` is `s`, `\400` is NUL); `\cX` is
    /// `toupper(X) & 0x1F` (`\c\` also takes a second backslash right after
    /// it); `\c` at the end of the body and an unknown escape stay as written.
    static func ansiCEscape(_ body: Scalars, _ i: Int) -> (Escape, Int) {
        guard i + 1 < body.count else { return (.text(["\\"]), i + 1) }
        let c = body[i + 1]
        let simple: UInt32? =
            switch c {
            case "a": 7
            case "b": 8
            case "e", "E": 27
            case "f": 12
            case "n": 10
            case "r": 13
            case "t": 9
            case "v": 11
            case "\\": 92
            case "'": 39
            case "\"": 34
            case "?": 63
            default: nil
            }
        if let simple { return (.code(simple), i + 2) }
        let most: Int? =
            switch c {
            case "x": 2
            case "u": 4
            case "U": 8
            default: nil
            }
        if let most {
            let j = digits(body, i + 2, Py.isASCIIHex, most)
            return j > i + 2 ? (.code(number(body[(i + 2)..<j], radix: 16)), j) : (.text(["\\", c]), i + 2)
        }
        if isOctal(c) {
            let j = digits(body, i + 1, isOctal, 3)
            return (.code(number(body[(i + 1)..<j], radix: 8) & 0xFF), j)
        }
        if c == "c", i + 2 < body.count {
            let x = body[i + 2]
            let byte: UInt32 =
                x.value < 0x80
                ? (x.value >= 0x61 && x.value <= 0x7A ? x.value - 0x20 : x.value)
                : UInt32(String(x).utf8.first!)  // C toupper on the first UTF-8 byte
            var j = i + 3
            if x == "\\", j < body.count, body[j] == "\\" { j += 1 }
            return (.code(byte & 0x1F), j)
        }
        return (.text(["\\", c]), i + 2)
    }

    /// A decoded escape, kept only when it is a word character, `.`, `/` or
    /// `-`; anything else reads as `_` (bash keeps the character inside the
    /// word, so it never splits the line the deny check reads). Code 0 is
    /// NUL; bash drops a `\U` escape at 0x80000000 or above.
    static func ansiCChar(_ code: UInt32) -> Scalars {
        if code == 0 { return ["\0"] }
        if code >= 0x8000_0000 { return [] }
        guard code <= 0x10FFFF, let ch = Unicode.Scalar(code) else { return ["_"] }
        return keepsInWord(ch) ? [ch] : ["_"]
    }

    /// What bash puts in the word for the body of a `$'...'`: escapes
    /// decoded and, with `cut`, nothing from a NUL on; without `cut` a NUL
    /// reads as `_`.
    static func ansiCBody(_ body: Scalars, cut: Bool) -> Scalars {
        var out: Scalars = []
        var i = 0
        while i < body.count {
            var piece: Scalars
            if body[i] == "\\" {
                let (value, j) = ansiCEscape(body, i)
                i = j
                switch value {
                case .code(let v): piece = ansiCChar(v)
                case .text(let t): piece = t
                }
            } else {
                piece = [body[i]]
                i += 1
            }
            if piece == ["\0"] {
                if cut { break }
                piece = ["_"]
            }
            out += piece
        }
        return out
    }

    // MARK: bash's reading of quotes

    /// Where a word starts, so a `#` there begins a comment.
    private static func wordStart(_ c: Unicode.Scalar) -> Bool {
        " \t\n;&|()<>".unicodeScalars.contains(c)
    }

    /// The here-document after `<<` at `text[i]`: its delimiter, whether any
    /// part of it is quoted, whether `<<-` strips leading tabs, and where
    /// the word ends.
    private static func heredocWord(_ text: Scalars, _ i0: Int, _ limit: Int) -> (Scalars, Bool, Bool, Int) {
        var i = i0
        let strip = i < limit && text[i] == "-"
        if strip { i += 1 }
        while i < limit, text[i] == " " || text[i] == "\t" { i += 1 }
        var j = i
        while j < limit, !Py.isSpace(text[j]), !";&|()<>".unicodeScalars.contains(text[j]) { j += 1 }
        let word = text[i..<j]
        let quoted = word.contains { $0 == "'" || $0 == "\"" || $0 == "\\" }
        return (word.filter { $0 != "'" && $0 != "\"" && $0 != "\\" }, quoted, strip, j)
    }

    /// Every line's (start, end) by its text, and by its text without
    /// leading tabs (for `<<-`): one pass, so a delimiter line is a lookup.
    private struct LineIndex {
        var exact: [ScalarKey: [(Int, Int)]] = [:]
        var tabs: [ScalarKey: [(Int, Int)]] = [:]

        init(_ text: Scalars) {
            var i = 0
            let n = text.count
            while i <= n {
                let j = text[i...].firstIndex(of: "\n")
                let end = j ?? n
                let line = text[i..<end]
                exact[ScalarKey(line), default: []].append((i, end))
                tabs[ScalarKey(line.drop { $0 == "\t" }), default: []].append((i, end))
                guard let j else { break }
                i = j + 1
            }
        }

        /// Where a body that starts at `i` ends: the start and end of its
        /// delimiter line, both `limit` when there is none before it.
        func end(_ i: Int, _ limit: Int, _ delim: Scalars, _ strip: Bool) -> (Int, Int) {
            let found = (strip ? tabs : exact)[ScalarKey(delim)] ?? []
            var lo = 0, hi = found.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if found[mid].0 < i { lo = mid + 1 } else { hi = mid }
            }
            if lo < found.count, found[lo].1 <= limit { return found[lo] }
            return (limit, limit)
        }
    }

    /// The closing backtick of the substitution opened at `text[i]`.
    private static func closingBacktick(_ text: Scalars, _ i: Int, _ limit: Int) -> Int {
        var j = i + 1
        while j < limit, text[j] != "`" { j += text[j] == "\\" ? 2 : 1 }
        return min(j, limit)
    }

    private enum Kind { case cmd, ar, dq, par, hd }

    private struct Context {
        var kind: Kind
        /// `)` or a backtick for a command substitution; nil otherwise.
        var closer: Unicode.Scalar?
        /// Open `(` before the closer.
        var depth = 0
        /// Where the context ends.
        var limit: Int
        /// Where the text goes on after it.
        var after: Int
        /// Open `case` words.
        var cases = 0
    }

    private static func find(_ text: Scalars, _ c: Unicode.Scalar, from: Int, to limit: Int) -> Int? {
        var j = from
        while j < limit {
            if text[j] == c { return j }
            j += 1
        }
        return nil
    }

    /// `$'...'` decoded only where bash decodes it: in a command (the text,
    /// `$(...)`, backticks), in arithmetic and in `${...}`, not in `'...'`,
    /// `"..."`, a comment or a here-document. A stack of contexts keeps it
    /// linear: every character is read once.
    private static func bashReading(_ text: Scalars, cut: Bool) -> Scalars {
        var out: Scalars = []
        out.reserveCapacity(text.count)
        let n = text.count
        var stack = [Context(kind: .cmd, closer: nil, limit: n, after: n)]
        var pending: [(Scalars, Bool, Bool)] = []
        var lines: LineIndex?
        var i = 0
        while true {
            while stack.count > 1, i >= stack[stack.count - 1].limit {
                let ctx = stack.removeLast()
                if i < ctx.after {
                    out += text[i..<ctx.after]
                    i = ctx.after
                }
            }
            if i >= n { break }
            let top = stack.count - 1
            let kind = stack[top].kind, closer = stack[top].closer, limit = stack[top].limit
            let c = text[i]
            if c == "\\" {
                let e = min(i + 2, limit)
                out += text[i..<e]
                i = e
                continue
            }
            if c == "`" {
                let close = closingBacktick(text, i, limit)
                stack.append(Context(kind: .cmd, closer: "`", limit: close, after: min(close + 1, limit)))
                out.append(c)
                i += 1
                continue
            }
            if c == "$", i + 1 < limit {
                let nxt = text[i + 1]
                if nxt == "$" {
                    out += ["$", "$"]
                    i += 2
                    continue
                }
                if nxt == "(", startsWith(text, "$((", at: i) {
                    stack.append(Context(kind: .ar, closer: nil, limit: limit, after: limit))
                    out += ["$", "(", "("]
                    i += 3
                    continue
                }
                if nxt == "(" {
                    stack.append(Context(kind: .cmd, closer: ")", limit: limit, after: limit))
                    out += ["$", "("]
                    i += 2
                    continue
                }
                if nxt == "{" {
                    stack.append(Context(kind: .par, closer: nil, limit: limit, after: limit))
                    out += ["$", "{"]
                    i += 2
                    continue
                }
                if nxt == "'", kind == .cmd || kind == .ar || kind == .par {
                    var j = i + 2
                    while j < limit, text[j] != "'" { j += text[j] == "\\" ? 2 : 1 }
                    if j >= limit {
                        out += text[i..<limit]
                        i = limit
                        continue
                    }
                    out += ansiCBody(Array(text[(i + 2)..<j]), cut: cut)
                    i = j + 1
                    continue
                }
                if nxt == "\"", kind == .cmd || kind == .par {
                    i += 1  // the $ of $"..." goes: the string reads like "..."
                    continue
                }
            }
            switch kind {
            case .dq:
                if c == "\"" { stack.removeLast() }
            case .par:
                if c == "}" {
                    stack.removeLast()  // bash ends ${...} at the first }
                } else if c == "\"" {
                    stack.append(Context(kind: .dq, closer: nil, limit: limit, after: limit))
                } else if c == "'" {
                    let j = find(text, "'", from: i + 1, to: limit).map { $0 + 1 } ?? limit
                    out += text[i..<j]
                    i = j
                    continue
                }
            case .ar:
                if c == "(" {
                    stack[top].depth += 1
                } else if c == ")", stack[top].depth > 0 {
                    stack[top].depth -= 1
                } else if c == ")" {
                    stack.removeLast()
                    let e = startsWith(text, "))", at: i) ? i + 2 : i + 1
                    out += text[i..<e]
                    i = e
                    continue
                }
            case .cmd:
                if c == "'" {
                    let j = find(text, "'", from: i + 1, to: limit).map { $0 + 1 } ?? limit
                    out += text[i..<j]
                    i = j
                    continue
                }
                let word = i == 0 || wordStart(text[i - 1])
                if c == "\"" {
                    stack.append(Context(kind: .dq, closer: nil, limit: limit, after: limit))
                } else if c == "(", startsWith(text, "((", at: i), word {
                    stack.append(Context(kind: .ar, closer: nil, limit: limit, after: limit))
                    out += ["(", "("]
                    i += 2
                    continue
                } else if c == "(", closer == ")" {
                    stack[top].depth += 1
                } else if c == ")", closer == ")", stack[top].depth > 0 {
                    stack[top].depth -= 1
                } else if c == ")", closer == ")", stack[top].cases == 0 {
                    stack.removeLast()
                } else if word, startsWith(text, "case", at: i), i + 4 < n, Py.isSpace(text[i + 4]) {
                    stack[top].cases += 1
                } else if word, startsWith(text, "esac", at: i),
                    i + 4 >= n || " \t\n;&|)".unicodeScalars.contains(text[i + 4])
                {
                    stack[top].cases = max(stack[top].cases - 1, 0)
                } else if c == "#", word {
                    var j = i
                    while j < limit, !isBreak(text[j]) { j += 1 }
                    out += text[i..<j]
                    i = j
                    continue
                } else if c == "<", startsWith(text, "<<", at: i), !startsWith(text, "<<<", at: i) {
                    let (delim, quoted, strip, j) = heredocWord(text, i + 2, limit)
                    if !delim.isEmpty { pending.append((delim, quoted, strip)) }
                    out += text[i..<j]
                    i = j
                    continue
                } else if c == "\n", !pending.isEmpty {
                    out.append(c)
                    i += 1
                    let (delim, quoted, strip) = pending.removeFirst()
                    if lines == nil { lines = LineIndex(text) }
                    let (bodyEnd, lineEnd) = lines!.end(i, limit, delim, strip)
                    if quoted {
                        out += text[i..<lineEnd]
                        i = lineEnd
                    } else {
                        stack.append(Context(kind: .hd, closer: nil, limit: bodyEnd, after: lineEnd))
                    }
                    continue
                }
            case .hd:
                break
            }
            out.append(c)
            i += 1
        }
        return out
    }

    /// Every `$'...'` replaced with what bash puts in the word, and `$"..."`
    /// read like `"..."`. With `quotes`, only where bash decodes one (see
    /// `bashReading`); without, every `$'` starts one. With `cut`, a NUL drops
    /// the rest of its string.
    static func ansiCStrings(_ text: Scalars, quotes: Bool = true, cut: Bool = true) -> Scalars {
        if quotes { return bashReading(text, cut: cut) }
        var out: Scalars = []
        var i = 0
        let n = text.count
        while i < n {
            let c = text[i]
            let nxt: Unicode.Scalar? = c == "$" && i + 1 < n ? text[i + 1] : nil
            if nxt == "\"" {
                i += 1
                continue
            }
            if nxt != "'" {
                out.append(c)
                i += 1
                continue
            }
            var j = i + 2
            while j < n, text[j] != "'" { j += text[j] == "\\" ? 2 : 1 }
            if j >= n {
                out += text[i...]
                break
            }
            out += ansiCBody(Array(text[(i + 2)..<j]), cut: cut)
            i = j + 1
        }
        return out
    }

    /// The `$'...'` reading Freefall had before it followed bash's quoting:
    /// `\xHH` and octal escapes in a body of word characters, `.`, `/` and
    /// `-`, cut at a NUL. `normalizeForDeny` checks it with the others, so
    /// the rules are never laxer than that reading.
    static func ansiCStringsV1(_ text: Scalars) -> Scalars {
        var out: Scalars = []
        var i = 0
        let n = text.count
        while i < n {
            guard text[i] == "$", i + 1 < n, text[i + 1] == "'" else {
                out.append(text[i])
                i += 1
                continue
            }
            // \$'((?:[\w./-]|\\x[0-9a-fA-F]{1,2}+|\\[0-7]{1,3}+)*+)'
            var j = i + 2
            while j < n {
                if keepsInWord(text[j]) {
                    j += 1
                } else if text[j] == "\\", j + 2 < n, text[j + 1] == "x", Py.isASCIIHex(text[j + 2]) {
                    j = digits(text, j + 2, Py.isASCIIHex, 2)
                } else if text[j] == "\\", j + 1 < n, isOctal(text[j + 1]) {
                    j = digits(text, j + 1, isOctal, 3)
                } else {
                    break
                }
            }
            guard j < n, text[j] == "'" else {
                out.append(text[i])
                i += 1
                continue
            }
            var body: Scalars = []
            var k = i + 2
            while k < j {
                if text[k] == "\\" {
                    let code: UInt32
                    if text[k + 1] == "x" {
                        let e = digits(text, k + 2, Py.isASCIIHex, 2)
                        code = number(text[(k + 2)..<e], radix: 16)
                        k = e
                    } else {
                        let e = digits(text, k + 1, isOctal, 3)
                        code = number(text[(k + 1)..<e], radix: 8)
                        k = e
                    }
                    let ch = Unicode.Scalar(code)!
                    body.append(code == 0 || keepsInWord(ch) ? ch : "_")
                } else {
                    body.append(text[k])
                    k += 1
                }
            }
            if let nul = body.firstIndex(of: "\0") { body.removeSubrange(nul...) }
            out += body
            i = j + 1
        }
        return out
    }

    /// Whether a `$'...'` anywhere in the text (also inside quotes) has a
    /// `\x`, `\u`, `\U` or octal escape that decodes to an ASCII letter or
    /// digit, the stuff of a command name, as in `$'\x73'udo`. Linear.
    static func ansiCSpellsCommand(_ text: Scalars) -> Bool {
        let n = text.count
        var i = find(text, dollarQuote: 0)
        while let start = i {
            var j = start + 2
            while j < n, text[j] != "'" {
                if text[j] != "\\" {
                    j += 1
                    continue
                }
                if j + 1 < n, "xuU01234567".unicodeScalars.contains(text[j + 1]) {
                    let (value, e) = ansiCEscape(text, j)
                    j = e
                    if case .code(let v) = value, v < 0x80, let ch = Unicode.Scalar(v),
                        Py.isASCIIAlpha(ch) || Py.isASCIIDigit(ch)
                    {
                        return true
                    }
                } else {
                    j += 2
                }
            }
            i = find(text, dollarQuote: max(j - 1, start + 2))
        }
        return false
    }

    private static func find(_ text: Scalars, dollarQuote from: Int) -> Int? {
        var i = from
        while i + 1 < text.count {
            if text[i] == "$", text[i + 1] == "'" { return i }
            i += 1
        }
        return nil
    }

    // MARK: normalization

    /// `normalizeForDeny` joins its readings with this: a line break ends
    /// each command and the `;` keeps `\s` in a rule from spanning two.
    static let readingsSeparator: Scalars = ["\n", ";", "\n"]

    /// A backslash before any character that types as Return removed with it.
    static func dropContinuations(_ text: Scalars) -> Scalars {
        var out: Scalars = []
        out.reserveCapacity(text.count)
        var i = 0
        while i < text.count {
            if text[i] == "\\", i + 1 < text.count, isBreak(text[i + 1]) {
                i += 2
                continue
            }
            out.append(text[i])
            i += 1
        }
        return out
    }

    /// The text as the shell reads it after a backslash before a line break:
    /// both gone (`su\` Return `do` is `sudo`). CR LF counts as one break.
    static func joinContinuations(_ text: Scalars) -> Scalars {
        var crlf: Scalars = []
        crlf.reserveCapacity(text.count)
        var i = 0
        while i < text.count {
            if text[i] == "\\", i + 2 < text.count, text[i + 1] == "\r", text[i + 2] == "\n" {
                i += 3
                continue
            }
            crlf.append(text[i])
            i += 1
        }
        return dropContinuations(crlf)
    }

    /// `${IFS}` and `$IFS` read as a space, a backslash line continuation
    /// (`\` LF or `\` CR LF) as a space.
    private static func spaces(_ text: Scalars) -> Scalars {
        var a: Scalars = []
        a.reserveCapacity(text.count)
        var i = 0
        while i < text.count {
            if startsWith(text, "${IFS}", at: i) {
                a.append(" ")
                i += 6
            } else if startsWith(text, "$IFS", at: i) {
                a.append(" ")
                i += 4
            } else {
                a.append(text[i])
                i += 1
            }
        }
        var b: Scalars = []
        b.reserveCapacity(a.count)
        i = 0
        while i < a.count {
            if a[i] == "\\", i + 2 < a.count, a[i + 1] == "\r", a[i + 2] == "\n" {
                b.append(" ")
                i += 3
            } else if a[i] == "\\", i + 1 < a.count, a[i + 1] == "\n" {
                b.append(" ")
                i += 2
            } else {
                b.append(a[i])
                i += 1
            }
        }
        return b
    }

    /// Quotes around a bare word vanish (`'sh'`, `"curl"`: `(['"])([\w./-]*)\1`
    /// becomes the word) and a backslash before an ASCII letter or digit goes
    /// (`s\udo`).
    private static func unquote(_ text: Scalars) -> Scalars {
        var a: Scalars = []
        a.reserveCapacity(text.count)
        var i = 0
        while i < text.count {
            let q = text[i]
            if q == "'" || q == "\"" {
                var j = i + 1
                while j < text.count, keepsInWord(text[j]) { j += 1 }
                if j < text.count, text[j] == q {
                    a += text[(i + 1)..<j]
                    i = j + 1
                    continue
                }
            }
            a.append(q)
            i += 1
        }
        var b: Scalars = []
        b.reserveCapacity(a.count)
        for (k, c) in a.enumerated() {
            if c == "\\", k + 1 < a.count, Py.isASCIIAlpha(a[k + 1]) || Py.isASCIIDigit(a[k + 1]) { continue }
            b.append(c)
        }
        return b
    }

    private static func distinct(_ list: [Scalars]) -> [Scalars] {
        var seen = Set<ScalarKey>()
        return list.filter { seen.insert(ScalarKey($0)).inserted }
    }

    /// Shell obfuscation undone, for the deny check only; the typed text is
    /// unchanged. Every way of reading `$'...'` (following bash's quoting or
    /// not, with the NUL cut or not, and the older reading) is kept: the
    /// result joins the distinct readings, so another reading can only add
    /// a deny.
    static func normalizeForDeny(_ text: Scalars) -> Scalars {
        let out = spaces(text)
        let readings = distinct(
            [ansiCStringsV1(out)]
                + [(true, true), (true, false), (false, true), (false, false)].map {
                    ansiCStrings(out, quotes: $0.0, cut: $0.1)
                })
        let done = distinct(readings.map(unquote))
        var joined: Scalars = []
        for (k, r) in done.enumerated() {
            if k > 0 { joined += readingsSeparator }
            joined += r
        }
        return joined
    }

    /// `normalizeForDeny` with only the older `$'...'` reading: the rules
    /// are checked never to deny less than this.
    static func normalizeForDenyV1(_ text: Scalars) -> Scalars {
        unquote(ansiCStringsV1(spaces(text)))
    }
}
