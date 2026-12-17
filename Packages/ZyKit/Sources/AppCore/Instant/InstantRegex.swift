import Foundation

/// A compiled pattern for the instant grammars. Patterns are constants of this
/// module, so a pattern that does not compile is a programming error (the
/// tests compile every one).
struct InstantRegex: @unchecked Sendable {
    // @unchecked: NSRegularExpression is immutable and documented as safe to
    // use from several threads at once.
    private let re: NSRegularExpression

    init(_ pattern: String, caseInsensitive: Bool = false) {
        do {
            re = try NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : [])
        } catch {
            preconditionFailure("instant pattern does not compile: \(pattern)")
        }
    }

    /// The first match anywhere in `s` (Python's `search`).
    func search(_ s: String) -> InstantMatch? {
        let ns = s as NSString
        return re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)).map { InstantMatch(result: $0, source: ns) }
    }

    /// A match that covers all of `s` (Python's `fullmatch`).
    func full(_ s: String) -> InstantMatch? {
        let ns = s as NSString
        let all = NSRange(location: 0, length: ns.length)
        guard let r = re.firstMatch(in: s, options: [.anchored], range: all), r.range == all else { return nil }
        return InstantMatch(result: r, source: ns)
    }

    func matches(_ s: String) -> Bool { search(s) != nil }

    /// `s` with the first match removed (Python's `re.sub(..., count=1)` with "").
    func removingFirst(in s: String) -> String {
        guard let m = search(s) else { return s }
        return (s as NSString).replacingCharacters(in: m.result.range, with: "")
    }

    /// `s` with every match removed.
    func removingAll(in s: String) -> String {
        let ns = s as NSString
        return re.stringByReplacingMatches(
            in: s, range: NSRange(location: 0, length: ns.length), withTemplate: "")
    }
}

struct InstantMatch {
    let result: NSTextCheckingResult
    let source: NSString

    /// Capture group `i`, or nil when it took no part in the match.
    func group(_ i: Int) -> String? {
        let r = result.range(at: i)
        return r.location == NSNotFound ? nil : source.substring(with: r)
    }

    func group(named name: String) -> String? {
        let r = result.range(withName: name)
        return r.location == NSNotFound ? nil : source.substring(with: r)
    }

    /// Start of the match, as a `String.Index` of the source.
    func start(in s: String) -> String.Index? {
        Range(result.range, in: s)?.lowerBound
    }
}

extension String {
    /// Python's `s.strip()`.
    var pyStripped: String { Py.strip(scalars).string }

    /// Python's `s.rstrip(chars)`.
    func pyRStrip(_ chars: Set<Unicode.Scalar>) -> String {
        var s = scalars
        while let last = s.last, chars.contains(last) { s.removeLast() }
        return s.string
    }

    /// Python's `s.lstrip(chars)`.
    func pyLStrip(_ chars: Set<Unicode.Scalar>) -> String {
        let s = scalars
        return Array(s.drop(while: chars.contains)).string
    }

    var scalarCount: Int { unicodeScalars.count }

    var containsSpace: Bool { unicodeScalars.contains(where: Py.isSpace) }
}

/// An integer from decimal digits of any script (Python's `int` of a `\d+`
/// match), or nil.
func instantDigits(_ s: String) -> Int? {
    var value = 0
    var any = false
    for c in s.unicodeScalars {
        guard let d = Py.digitValue(c) else { return nil }
        value = value * 10 + d
        any = true
        if value > 1_000_000 { return nil }
    }
    return any ? value : nil
}
