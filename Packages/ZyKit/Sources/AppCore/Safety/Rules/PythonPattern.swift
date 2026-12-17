// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// The `re` flags the ported Python patterns use.
struct PyFlags: OptionSet, Sendable {
    let rawValue: Int
    /// `re.I`.
    static let ignoreCase = PyFlags(rawValue: 1)
    /// `re.M`.
    static let multiline = PyFlags(rawValue: 2)
    /// `re.X`.
    static let verbose = PyFlags(rawValue: 4)
}

/// Python `re` patterns, rewritten for ICU (`NSRegularExpression`) so they
/// read text exactly as Python 3.13 does.
///
/// The safety rules are kept as Freefall wrote them in Python. The two engines
/// both backtrack, but read characters differently, so every construct whose
/// meaning differs is spelled out explicitly:
///
/// - `\w`, `\s`, `\d` become Python's own character sets
///   (`PythonCharacterTables`: Unicode 15.1, `\s` with U+001C...U+001F),
///   `\b` becomes look-around on Python's `\w`.
/// - IGNORECASE is never handed to ICU, which folds case fully (`ss` would
///   match `ß`). Each letter becomes the set Python matches: both cases, plus
///   `İ ı` for `i`, the Kelvin sign for `k` and the long s for `s`.
/// - `^`, `$` and `.` follow Python: only a line feed ends a line, and `$`
///   without MULTILINE also matches before a final line feed.
/// - Every other literal is written as `\x{...}`, so no character means
///   something else to ICU (`[`, `&&` and `--` inside a class, `#`, spaces).
///
/// Constructs the ported patterns do not use (backreferences, named groups,
/// `\B`, `\W` inside a class, DOTALL) stop the program with a message at
/// first use; every pattern is compiled by the tests.
enum PyPattern {
    typealias Ranges = [(UInt32, UInt32)]

    static let word: Ranges = pairs(PythonCharacterTables.word)
    static let space: Ranges = pairs(PythonCharacterTables.space)
    static let digit: Ranges = stride(from: 0, to: PythonCharacterTables.digitValues.count, by: 3).map {
        (PythonCharacterTables.digitValues[$0], PythonCharacterTables.digitValues[$0 + 1])
    }

    static let wordClass = set(word, negated: false)
    static let spaceClass = set(space, negated: false)
    static let digitClass = set(digit, negated: false)
    static let boundary = "(?:(?<=\(wordClass))(?!\(wordClass))|(?<!\(wordClass))(?=\(wordClass)))"

    private static func pairs(_ flat: [UInt32]) -> Ranges {
        stride(from: 0, to: flat.count, by: 2).map { (flat[$0], flat[$0 + 1]) }
    }

    /// The characters Python's IGNORECASE matches for the pattern character
    /// `c` (`unicode_tolower` equivalence plus Python's special pairs).
    static func caseVariants(_ c: UInt32) -> [UInt32] {
        if (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) {
            let lower = c | 0x20
            var out = [lower, lower - 0x20]
            switch lower {
            case 0x69: out += [0x130, 0x131]  // i: İ ı
            case 0x6B: out += [0x212A]  // k: Kelvin sign
            case 0x73: out += [0x17F]  // s: long s
            default: break
            }
            return out
        }
        guard c >= 0x80, let s = Unicode.Scalar(c) else { return [c] }
        var out = [c]
        let p = s.properties
        for m in [p.lowercaseMapping, p.uppercaseMapping, p.titlecaseMapping] {
            let u = Array(m.unicodeScalars)
            if u.count == 1, u[0].value != c { out.append(u[0].value) }
        }
        if c == 0xDF { out.append(0x1E9E) }  // ß and capital sharp s lower to the same letter
        if c == 0x1E9E { out.append(0xDF) }
        return out
    }

    static func escape(_ c: UInt32) -> String {
        if (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) {
            return String(Unicode.Scalar(c)!)
        }
        return "\\x{" + String(c, radix: 16) + "}"
    }

    /// An ICU set from sorted or unsorted ranges.
    static func set(_ ranges: Ranges, negated: Bool) -> String {
        let sorted = ranges.sorted { $0.0 < $1.0 }
        var merged: Ranges = []
        for r in sorted {
            if let last = merged.last, r.0 <= last.1 &+ 1 {
                merged[merged.count - 1].1 = max(last.1, r.1)
            } else {
                merged.append(r)
            }
        }
        var out = negated ? "[^" : "["
        for (a, b) in merged {
            out += escape(a)
            if b != a { out += "-" + escape(b) }
        }
        return out + "]"
    }

    /// The ICU pattern for a Python pattern compiled with `flags`.
    static func translate(_ source: String, _ flags: PyFlags) -> String {
        var t = Translator(p: Array(source.unicodeScalars), flags: flags)
        return t.run()
    }

    private struct Translator {
        let p: [Unicode.Scalar]
        var flags: PyFlags
        var i = 0
        var out = ""

        init(p: [Unicode.Scalar], flags: PyFlags) {
            self.p = p
            self.flags = flags
        }

        func unsupported(_ what: String) -> Never {
            preconditionFailure("PyPattern: \(what) is not translated (pattern \(String(String.UnicodeScalarView(p))))")
        }

        mutating func run() -> String {
            // Global inline flags at the start: (?i), (?x), (?m).
            while i + 2 < p.count, p[i] == "(", p[i + 1] == "?", "imx".unicodeScalars.contains(p[i + 2]) {
                var j = i + 2
                var f = flags
                while j < p.count, p[j] != ")" {
                    switch p[j] {
                    case "i": f.insert(.ignoreCase)
                    case "m": f.insert(.multiline)
                    case "x": f.insert(.verbose)
                    default: unsupported("inline flag \(p[j])")
                    }
                    j += 1
                }
                flags = f
                i = j + 1
            }
            while i < p.count {
                let c = p[i]
                if flags.contains(.verbose) {
                    if " \t\n\r\u{0B}\u{0C}".unicodeScalars.contains(c) {
                        i += 1
                        continue
                    }
                    if c == "#" {
                        while i < p.count, p[i] != "\n" { i += 1 }
                        continue
                    }
                }
                switch c {
                case "\\":
                    escapeOutside()
                case "[":
                    out += charClass()
                case "(":
                    group()
                case ")", "|", "*", "+", "?":
                    out.unicodeScalars.append(c)
                    i += 1
                case "{":
                    if let q = quantifier() {
                        out += q
                    } else {
                        literal(c.value)
                        i += 1
                    }
                case "^":
                    out += flags.contains(.multiline) ? "(?:\\A|(?<=\\x{a}))" : "\\A"
                    i += 1
                case "$":
                    out += flags.contains(.multiline) ? "(?=\\x{a}|\\z)" : "(?=\\x{a}?\\z)"
                    i += 1
                case ".":
                    out += "[^\\x{a}]"
                    i += 1
                default:
                    literal(c.value)
                    i += 1
                }
            }
            return out
        }

        mutating func literal(_ c: UInt32) {
            if flags.contains(.ignoreCase) {
                let v = PyPattern.caseVariants(c)
                if v.count > 1 {
                    out += PyPattern.set(v.map { ($0, $0) }, negated: false)
                    return
                }
            }
            out += PyPattern.escape(c)
        }

        /// `{m}`, `{m,}`, `{,n}`, `{m,n}` (with a following `+` or `?`
        /// handled as the next token); nil when the `{` is a literal.
        mutating func quantifier() -> String? {
            var j = i + 1
            var lo = "", hi = ""
            while j < p.count, Py.isASCIIDigit(p[j]) {
                lo.unicodeScalars.append(p[j])
                j += 1
            }
            var comma = false
            if j < p.count, p[j] == "," {
                comma = true
                j += 1
                while j < p.count, Py.isASCIIDigit(p[j]) {
                    hi.unicodeScalars.append(p[j])
                    j += 1
                }
            }
            guard j < p.count, p[j] == "}", !(lo.isEmpty && hi.isEmpty) else { return nil }
            i = j + 1
            if !comma { return "{\(lo)}" }
            return "{\(lo.isEmpty ? "0" : lo),\(hi)}"
        }

        mutating func group() {
            guard i + 1 < p.count, p[i + 1] == "?" else {
                out += "("
                i += 1
                return
            }
            let a = i + 2 < p.count ? p[i + 2] : " "
            let b = i + 3 < p.count ? p[i + 3] : " "
            switch (a, b) {
            case (":", _), ("=", _), ("!", _):
                out += "(?" + String(a)
                i += 3
            case ("<", "="), ("<", "!"):
                out += "(?<" + String(b)
                i += 4
            default:
                unsupported("group (?\(a)\(b)")
            }
        }

        /// Code point of `\xHH`, `\uHHHH`, `\UHHHHHHHH` at `i` (the backslash).
        mutating func hexEscape(_ digits: Int) -> UInt32 {
            let start = i + 2
            guard start + digits <= p.count else { unsupported("short hex escape") }
            var v: UInt32 = 0
            for k in start..<(start + digits) {
                guard let d = Int(String(p[k]), radix: 16) else { unsupported("bad hex escape") }
                v = v * 16 + UInt32(d)
            }
            i = start + digits
            return v
        }

        /// A character escape shared by both contexts, or nil.
        mutating func characterEscape(inClass: Bool) -> UInt32? {
            let n = p[i + 1]
            switch n {
            case "n": i += 2; return 0x0A
            case "r": i += 2; return 0x0D
            case "t": i += 2; return 0x09
            case "f": i += 2; return 0x0C
            case "v": i += 2; return 0x0B
            case "a": i += 2; return 0x07
            case "x": return hexEscape(2)
            case "u": return hexEscape(4)
            case "U": return hexEscape(8)
            case "b" where inClass: i += 2; return 0x08
            default:
                if Py.isASCIIDigit(n) { unsupported("backreference or octal escape \\\(n)") }
                if Py.isASCIIAlpha(n) { return nil }
                i += 2
                return n.value
            }
        }

        mutating func escapeOutside() {
            guard i + 1 < p.count else { unsupported("trailing backslash") }
            let n = p[i + 1]
            switch n {
            case "w": out += PyPattern.wordClass
            case "s": out += PyPattern.spaceClass
            case "d": out += PyPattern.digitClass
            case "W": out += PyPattern.set(PyPattern.word, negated: true)
            case "S": out += PyPattern.set(PyPattern.space, negated: true)
            case "D": out += PyPattern.set(PyPattern.digit, negated: true)
            case "b": out += PyPattern.boundary
            case "A": out += "\\A"
            case "Z": out += "\\z"
            default:
                guard let c = characterEscape(inClass: false) else { unsupported("escape \\\(n)") }
                literal(c)
                return
            }
            i += 2
        }

        /// One `[...]` at `i`: Python's members, case variants added under
        /// IGNORECASE (the `\w \s \d` sets need none).
        mutating func charClass() -> String {
            i += 1
            var negated = false
            if i < p.count, p[i] == "^" {
                negated = true
                i += 1
            }
            var ranges: Ranges = []
            var first = true
            func member(_ t: inout Translator) -> UInt32? {
                let c = t.p[t.i]
                if c == "\\" {
                    guard t.i + 1 < t.p.count else { t.unsupported("class ends in a backslash") }
                    switch t.p[t.i + 1] {
                    case "w":
                        ranges += PyPattern.word
                        t.i += 2
                        return nil
                    case "s":
                        ranges += PyPattern.space
                        t.i += 2
                        return nil
                    case "d":
                        ranges += PyPattern.digit
                        t.i += 2
                        return nil
                    default:
                        guard let v = t.characterEscape(inClass: true) else {
                            t.unsupported("escape \\\(t.p[t.i + 1]) in a class")
                        }
                        return v
                    }
                }
                t.i += 1
                return c.value
            }
            while i < p.count, p[i] != "]" || first {
                first = false
                guard let lo = member(&self) else { continue }
                if i + 1 < p.count, p[i] == "-", p[i + 1] != "]" {
                    i += 1
                    guard let hi = member(&self) else { unsupported("range ending in a class escape") }
                    precondition(lo <= hi, "PyPattern: bad range")
                    add(lo, hi, &ranges)
                } else {
                    add(lo, lo, &ranges)
                }
            }
            guard i < p.count else { unsupported("unterminated class") }
            i += 1
            return PyPattern.set(ranges, negated: negated)
        }

        func add(_ lo: UInt32, _ hi: UInt32, _ ranges: inout Ranges) {
            ranges.append((lo, hi))
            guard flags.contains(.ignoreCase) else { return }
            precondition(hi - lo < 0x400, "PyPattern: large range under IGNORECASE")
            for c in lo...hi {
                for v in PyPattern.caseVariants(c) where v != c { ranges.append((v, v)) }
            }
        }
    }
}

/// A compiled Python pattern. Searches report Python's answers; offsets are
/// Unicode scalar offsets, as Python's.
///
/// ICU has no step limit like Python's absence of one, so every search runs
/// against a deadline: a search that takes longer is reported as `timedOut`,
/// and each caller decides which way that fails (the deny rules deny).
final class PyRegex: Sendable {
    enum Outcome: Equatable {
        case match(Range<Int>)
        case noMatch
        case timedOut
    }

    /// How long one search may run. The slowest adversarial input at the
    /// 2,000-character `type` cap takes a few milliseconds.
    static let deadline: Duration = .seconds(1)

    let source: String
    private let regex: NSRegularExpression

    init(_ pattern: String, _ flags: PyFlags = []) {
        source = pattern
        let icu = PyPattern.translate(pattern, flags)
        do {
            regex = try NSRegularExpression(pattern: icu, options: [.useUnixLineSeparators])
        } catch {
            preconditionFailure("PyRegex: pattern does not compile in ICU: \(error)")
        }
    }

    /// `pattern.search(text, pos)` as UTF-16 offsets.
    private func first(_ ns: NSString, from utf16: Int) -> (NSRange?, Bool) {
        var found: NSRange?
        var timedOut = false
        let clock = ContinuousClock()
        let end = clock.now.advanced(by: Self.deadline)
        let range = NSRange(location: utf16, length: ns.length - utf16)
        regex.enumerateMatches(in: ns as String, options: [.reportProgress], range: range) { m, _, stop in
            if let m {
                found = m.range
                stop.pointee = true
            } else if clock.now > end {
                timedOut = true
                stop.pointee = true
            }
        }
        return (found, timedOut && found == nil)
    }

    /// `pattern.search(text)`: true, false, or nil when the search ran out of time.
    func search(_ text: String) -> Bool? {
        let (m, timedOut) = first(text as NSString, from: 0)
        if timedOut { return nil }
        return m != nil
    }

    /// `pattern.search(text)` on scalars, with the match in scalar offsets.
    func search(_ text: Scalars) -> Outcome {
        let ns = text.string as NSString
        let (m, timedOut) = first(ns, from: 0)
        if timedOut { return .timedOut }
        guard let m else { return .noMatch }
        let map = UTF16Map(text)
        return .match(map.scalar(m.location)..<map.scalar(m.location + m.length))
    }

    /// `pattern.finditer(text)` in scalar offsets; nil when a search ran out of time.
    func matches(_ text: Scalars) -> [Range<Int>]? {
        let ns = text.string as NSString
        let map = UTF16Map(text)
        var out: [Range<Int>] = []
        var pos = 0
        while pos <= ns.length {
            let (m, timedOut) = first(ns, from: pos)
            if timedOut { return nil }
            guard let m else { break }
            out.append(map.scalar(m.location)..<map.scalar(m.location + m.length))
            pos = m.length == 0 ? m.location + 1 : m.location + m.length
        }
        return out
    }

    /// `pattern.sub(replacement, text)` with a literal replacement.
    func replacing(in text: String, with replacement: String) -> String {
        regex.stringByReplacingMatches(
            in: text, range: NSRange(location: 0, length: (text as NSString).length),
            withTemplate: NSRegularExpression.escapedTemplate(for: replacement))
    }
}

/// UTF-16 offsets of a scalar array, to report matches in scalar offsets.
struct UTF16Map {
    private var starts: [Int] = []

    init(_ s: Scalars) {
        starts.reserveCapacity(s.count + 1)
        var u = 0
        for c in s {
            starts.append(u)
            u += c.value > 0xFFFF ? 2 : 1
        }
        starts.append(u)
    }

    /// The scalar index starting at UTF-16 offset `u`.
    func scalar(_ u: Int) -> Int {
        var lo = 0, hi = starts.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if starts[mid] < u { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }
}
