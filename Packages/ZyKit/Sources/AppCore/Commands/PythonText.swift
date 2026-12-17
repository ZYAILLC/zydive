// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// Text as the command grammar reads it: a sequence of Unicode scalars.
///
/// The grammar is defined by Freefall's Python parser, which works on code
/// points. Swift's `String` compares and searches by grapheme cluster with
/// canonical equivalence (`"\u{37E}" == ";"` is true in Swift, false in
/// Python), so every rule here works on scalar arrays instead.
typealias Scalars = [Unicode.Scalar]

extension String {
    var scalars: Scalars { Array(unicodeScalars) }
}

extension Array where Element == Unicode.Scalar {
    init(_ ascii: StaticString) {
        self = String(describing: ascii).scalars
    }

    var string: String {
        var s = String.UnicodeScalarView()
        s.append(contentsOf: self)
        return String(s)
    }
}

extension ArraySlice where Element == Unicode.Scalar {
    var string: String {
        var s = String.UnicodeScalarView()
        s.append(contentsOf: self)
        return String(s)
    }
}

/// Python 3.13's `str` and `re` character semantics (Unicode 15.1), from
/// `PythonCharacterTables`. Only what the grammar needs.
enum Py {
    // MARK: character classes

    @inline(__always)
    static func inRanges(_ table: [UInt32], _ cp: UInt32) -> Bool {
        // Flat `first, last` pairs, sorted.
        var lo = 0
        var hi = table.count / 2
        while lo < hi {
            let mid = (lo + hi) / 2
            if cp < table[2 * mid] {
                hi = mid
            } else if cp > table[2 * mid + 1] {
                lo = mid + 1
            } else {
                return true
            }
        }
        return false
    }

    /// `c.isspace()`, and `\s` in a str pattern.
    @inline(__always)
    static func isSpace(_ c: Unicode.Scalar) -> Bool {
        let v = c.value
        if v < 0x80 { return (v >= 0x9 && v <= 0xD) || (v >= 0x1C && v <= 0x20) }
        return inRanges(PythonCharacterTables.space, v)
    }

    /// `c.isprintable()`.
    @inline(__always)
    static func isPrintable(_ c: Unicode.Scalar) -> Bool {
        let v = c.value
        if v < 0x80 { return v >= 0x20 && v < 0x7F }
        return inRanges(PythonCharacterTables.printable, v)
    }

    /// `s.isprintable()` (true for the empty string).
    static func isPrintable<C: Collection>(_ s: C) -> Bool where C.Element == Unicode.Scalar {
        s.allSatisfy(isPrintable)
    }

    /// `\w` in a str pattern: what `\b` looks at.
    @inline(__always)
    static func isWord(_ c: Unicode.Scalar) -> Bool {
        let v = c.value
        if v < 0x80 {
            return (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A) || v == 0x5F
        }
        return inRanges(PythonCharacterTables.word, v)
    }

    /// `unicodedata.category(c) == "Cf"`.
    static func isFormat(_ c: Unicode.Scalar) -> Bool {
        inRanges(PythonCharacterTables.format, c.value)
    }

    /// A non-ASCII character whose NFKC form holds `/ ? # @ :`.
    static func isNFKCURLDelimiter(_ c: Unicode.Scalar) -> Bool {
        inRanges(PythonCharacterTables.nfkcURLDelimiters, c.value)
    }

    /// The value of a decimal digit of any script (`\d`), as `int()` reads it.
    @inline(__always)
    static func digitValue(_ c: Unicode.Scalar) -> Int? {
        let v = c.value
        if v < 0x80 { return (v >= 0x30 && v <= 0x39) ? Int(v - 0x30) : nil }
        let t = PythonCharacterTables.digitValues
        var lo = 0
        var hi = t.count / 3
        while lo < hi {
            let mid = (lo + hi) / 2
            if v < t[3 * mid] {
                hi = mid
            } else if v > t[3 * mid + 1] {
                lo = mid + 1
            } else {
                return Int(t[3 * mid + 2] + (v - t[3 * mid]))
            }
        }
        return nil
    }

    @inline(__always)
    static func isDigit(_ c: Unicode.Scalar) -> Bool { digitValue(c) != nil }

    @inline(__always)
    static func isASCIIAlpha(_ c: Unicode.Scalar) -> Bool {
        let v = c.value
        return (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A)
    }

    @inline(__always)
    static func isASCIIDigit(_ c: Unicode.Scalar) -> Bool { c.value >= 0x30 && c.value <= 0x39 }

    @inline(__always)
    static func isASCIIHex(_ c: Unicode.Scalar) -> Bool {
        let v = c.value
        return (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x46) || (v >= 0x61 && v <= 0x66)
    }

    @inline(__always)
    static func isASCIIUpper(_ c: Unicode.Scalar) -> Bool { c.value >= 0x41 && c.value <= 0x5A }

    // MARK: str methods

    /// `s.strip()`.
    static func strip<C: BidirectionalCollection>(_ s: C) -> Scalars where C.Element == Unicode.Scalar {
        guard let first = s.firstIndex(where: { !isSpace($0) }) else { return [] }
        let last = s.lastIndex(where: { !isSpace($0) })!
        return Array(s[first...last])
    }

    /// `s.lstrip()`.
    static func lstrip<C: Collection>(_ s: C) -> Scalars where C.Element == Unicode.Scalar {
        guard let first = s.firstIndex(where: { !isSpace($0) }) else { return [] }
        return Array(s[first...])
    }

    /// `s.split()`: runs of whitespace, no empty parts.
    static func split<C: Collection>(_ s: C) -> [Scalars] where C.Element == Unicode.Scalar {
        s.split(whereSeparator: isSpace).map { Array($0) }
    }

    /// `" ".join(s.split())`.
    static func squash<C: Collection>(_ s: C) -> Scalars where C.Element == Unicode.Scalar {
        var out: Scalars = []
        for part in s.split(whereSeparator: isSpace) {
            if !out.isEmpty { out.append(" ") }
            out.append(contentsOf: part)
        }
        return out
    }

    /// `s.lower()`.
    ///
    /// Characters Python 3.13 does not lower (letters new in Unicode 16 and
    /// later) stay as they are; the others use the full lowercase mapping,
    /// which agrees with Python on every letter Python knows. Capital sigma
    /// becomes final sigma in Python's Final_Sigma context. Case properties
    /// for that context come from Swift's newer Unicode: next to a character
    /// new since Unicode 16 the choice can differ from Python's. No key name
    /// or command word holds a sigma.
    static func lower(_ s: Scalars) -> Scalars {
        if s.allSatisfy({ $0.value < 0x80 }) {
            return s.map { isASCIIUpper($0) ? Unicode.Scalar($0.value + 0x20)! : $0 }
        }
        var out: Scalars = []
        out.reserveCapacity(s.count)
        for (i, c) in s.enumerated() {
            let v = c.value
            if v < 0x80 {
                out.append(isASCIIUpper(c) ? Unicode.Scalar(v + 0x20)! : c)
            } else if v == 0x3A3 {
                out.append(finalSigma(s, at: i) ? "\u{3C2}" : "\u{3C3}")
            } else if inRanges(PythonCharacterTables.lowered, v) {
                out.append(contentsOf: c.properties.lowercaseMapping.unicodeScalars)
            } else {
                out.append(c)
            }
        }
        return out
    }

    /// `\p{cased}\p{case-ignorable}* U+03A3 !(\p{case-ignorable}* \p{cased})`.
    private static func finalSigma(_ s: Scalars, at i: Int) -> Bool {
        var j = i - 1
        while j >= 0, s[j].properties.isCaseIgnorable { j -= 1 }
        guard j >= 0, s[j].properties.isCased else { return false }
        var k = i + 1
        while k < s.count, s[k].properties.isCaseIgnorable { k += 1 }
        return k == s.count || !s[k].properties.isCased
    }

    /// `repr(s)` for a str.
    static func repr(_ s: Scalars) -> String {
        let hasSingle = s.contains("'"), hasDouble = s.contains("\"")
        let quote: Unicode.Scalar = hasSingle && !hasDouble ? "\"" : "'"
        var out = String.UnicodeScalarView()
        out.append(quote)
        func hex(_ v: UInt32, _ width: Int) -> String {
            let h = String(v, radix: 16)
            return String(repeating: "0", count: max(0, width - h.count)) + h
        }
        for c in s {
            let v = c.value
            if c == quote || c == "\\" {
                out.append("\\")
                out.append(c)
            } else if c == "\t" {
                out.append(contentsOf: "\\t".unicodeScalars)
            } else if c == "\n" {
                out.append(contentsOf: "\\n".unicodeScalars)
            } else if c == "\r" {
                out.append(contentsOf: "\\r".unicodeScalars)
            } else if v < 0x20 || v == 0x7F {
                out.append(contentsOf: ("\\x" + hex(v, 2)).unicodeScalars)
            } else if v < 0x80 || isPrintable(c) {
                out.append(c)
            } else if v <= 0xFF {
                out.append(contentsOf: ("\\x" + hex(v, 2)).unicodeScalars)
            } else if v <= 0xFFFF {
                out.append(contentsOf: ("\\u" + hex(v, 4)).unicodeScalars)
            } else {
                out.append(contentsOf: ("\\U" + hex(v, 8)).unicodeScalars)
            }
        }
        out.append(quote)
        return String(out)
    }

    static func repr(_ s: String) -> String { repr(s.scalars) }

    /// The text with every decimal digit of any script as its ASCII digit;
    /// nil when another non-ASCII character is in it.
    private static func asciiDigits<C: Collection>(_ s: C) -> String? where C.Element == Unicode.Scalar {
        var out = String.UnicodeScalarView()
        for c in s {
            if let d = digitValue(c) {
                out.append(Unicode.Scalar(UInt8(0x30 + d)))
            } else if c.value < 0x80 {
                out.append(c)
            } else {
                return nil
            }
        }
        return String(out)
    }

    /// `float(s)` for text already matched by `-?\d+(?:\.\d+)?`.
    static func float<C: Collection>(_ s: C) -> Double? where C.Element == Unicode.Scalar {
        asciiDigits(s).flatMap { Double($0) }
    }

    /// `int(s)` for text already matched by `\d+` (at most 18 digits).
    static func int<C: Collection>(_ s: C) -> Int? where C.Element == Unicode.Scalar {
        asciiDigits(s).flatMap { Int($0) }
    }

    /// `round(x)`: halves go to the even integer. `x` must fit an Int.
    static func round(_ x: Double) -> Int { Int(x.rounded(.toNearestOrEven)) }

    // MARK: re helpers

    /// `\b` at position `i` of `s`: a word character on exactly one side.
    @inline(__always)
    static func boundary(_ s: Scalars, _ i: Int) -> Bool {
        let before = i > 0 && isWord(s[i - 1])
        let after = i < s.count && isWord(s[i])
        return before != after
    }

    /// The end of `-?\d+(?:\.\d+)?` matched at `i`, or nil.
    static func numberEnd(_ s: Scalars, from i: Int) -> Int? {
        var j = i
        if j < s.count, s[j] == "-" { j += 1 }
        let digits = j
        while j < s.count, isDigit(s[j]) { j += 1 }
        guard j > digits else { return nil }
        if j + 1 < s.count, s[j] == ".", isDigit(s[j + 1]) {
            j += 2
            while j < s.count, isDigit(s[j]) { j += 1 }
        }
        return j
    }

    /// Python's IGNORECASE match of an ASCII pattern character `p` against `c`
    /// (str pattern): the letter, its other case, and the characters Python
    /// folds to it (`İ` and `ı` for i, the Kelvin sign for k, long s for s).
    @inline(__always)
    static func foldMatch(_ p: Unicode.Scalar, _ c: Unicode.Scalar) -> Bool {
        if p == c { return true }
        let pv = p.value
        guard (pv >= 0x61 && pv <= 0x7A) || (pv >= 0x41 && pv <= 0x5A) else { return false }
        let lowerP = pv | 0x20
        let v = c.value
        if v < 0x80 { return (v | 0x20) == lowerP && isASCIIAlpha(c) }
        switch lowerP {
        case 0x69: return v == 0x130 || v == 0x131  // i: İ ı
        case 0x6B: return v == 0x212A  // k: Kelvin sign
        case 0x73: return v == 0x17F  // s: long s
        default: return false
        }
    }
}
