// Portions derived from Freefall (MIT). See NOTICE.
import Foundation
import Testing

@testable import AppCore

/// The command grammar against Freefall's Python parser, on every case of
/// `fixtures/lines.json`: every parsed line, every streamed session, every
/// key name and combo, every code point as a one-character key, secret and
/// link texts, and templates swept over 17,228 code points. Any difference
/// fails; nothing is accepted.
@Suite struct LinesParityTests {
    static let sentinel = "\u{27E6}c\u{27E7}"
    static let reprSentinel = "\u{27E6}r\u{27E7}"
    static let alphabet = Array("0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ-_".unicodeScalars)

    var f: JSON { ParityFixtures.lines }

    func table(_ e: JSON) -> ElementTable? {
        e.int.map { ParityFixtures.tables[$0] }
    }

    func report(_ what: String, _ n: Int, _ diffs: [String], sourceLocation: SourceLocation = #_sourceLocation) {
        print("\(what) parity: \(n) cases, \(diffs.count) differences")
        #expect(
            diffs.isEmpty, "\(diffs.count) differences:\n\(diffs.prefix(40).joined(separator: "\n"))",
            sourceLocation: sourceLocation)
    }

    @Test func everyLineParsesLikePython() {
        let lines = f["lines"].array
        var diffs: [String] = []
        for c in lines {
            let t = table(c["e"])
            let got = project(
                CommandParser.parseCompatible(
                    c["l"].string!, width: c["w"].int, height: c["h"].int, index: c["i"].int!, elements: t),
                table: t)
            if got != c["o"] {
                diffs.append("\(Show.text(c["l"].string!))\n  swift  \(got)\n  python \(c["o"])")
            }
        }
        #expect(lines.count > 20_000)
        report("line", lines.count, diffs)
    }

    @Test func everyStreamedSessionParsesLikePython() throws {
        let sessions = f["sessions"].array
        var diffs: [String] = []
        var ops = 0
        for s in sessions {
            let t = table(s["e"])
            let space = try #require(CoordinateSpace(rawValue: s["space"].string!))
            var p = try LineParser(
                width: s["w"].int, height: s["h"].int, space: space, elements: t, grammar: .compatible)
            for (op, want) in zip(s["ops"].array, s["results"].array) {
                ops += 1
                let got = op[0].string == "feed" ? p.feed(op[1].string!) : p.flush()
                let projected = JSON.array(got.map { project($0, table: t) })
                if projected != want { diffs.append("\(op) -> swift \(projected) python \(want)") }
            }
            let prose = JSON.array(p.prose.map(JSON.string))
            if prose != s["prose"] || p.count != s["count"].int {
                diffs.append("prose or count after \(s["ops"]): swift \(prose) \(p.count)")
            }
        }
        #expect(sessions.count == 332)
        report("session (\(ops) feeds and flushes)", sessions.count, diffs)
    }

    @Test func keyNamesAndCombosMatchPython() {
        var diffs: [String] = []
        let cases = f["keys"].array
        for k in cases {
            let s = k[1].string!
            let got: JSON =
                k[0].string == "key"
                ? Keys.normalize(s).map(JSON.string) ?? .null
                : Keys.parseCombo(s).map { .array($0.map(JSON.string)) } ?? .null
            if got != k[2] { diffs.append("\(k[0]) \(Show.text(s)): swift \(got) python \(k[2])") }
        }
        report("key name and combo", cases.count, diffs)
    }

    @Test func everyCodePointAsAKeyMatchesPython() {
        let single = f["single_keys"].object
        var diffs: [String] = []
        var n = 0
        for cp in UInt32(0)...0x10FFFF {
            guard let c = Unicode.Scalar(cp) else { continue }
            n += 1
            let got = Keys.normalize([c]).map { JSON.string($0.string) } ?? .null
            let want = single[String(cp)] ?? .null
            if got != want { diffs.append(String(format: "U+%04X: ", cp) + "swift \(got) python \(want)") }
        }
        report("single key", n, diffs)
    }

    @Test func secretAskingAndLinksMatchPython() {
        let texts = f["texts"].array
        var diffs: [String] = []
        for t in texts {
            let s = t[0].string!
            if CommandParser.asksForSecret(s) != (t[1].int == 1) { diffs.append("asksForSecret \(Show.text(s))") }
            let want = t[2].string ?? s
            if !CommandParser.stripLinks(s).unicodeScalars.elementsEqual(want.unicodeScalars) {
                diffs.append("stripLinks \(Show.text(s))")
            }
        }
        report("text", texts.count, diffs)
    }

    /// The sample element table the sweeps use.
    static let sweepTable = ElementTable(
        id: "t1", frameSeq: 0,
        items: [
            1: UIElementInfo(id: 1, role: "AXTextField", title: "Search", rect: PixelRect(x: 10, y: 10, width: 200, height: 20)),
            2: UIElementInfo(id: 2, role: "AXButton", title: "Send", rect: PixelRect(x: 220, y: 10, width: 40, height: 20)),
            3: UIElementInfo(
                id: 3, role: "AXButton", title: "Archive", rect: PixelRect(x: 10, y: 40, width: 40, height: 20),
                enabled: false),
            4: UIElementInfo(id: 4, role: "AXButton", help: "Move to Trash", rect: PixelRect(x: 60, y: 40, width: 20, height: 20)),
            5: UIElementInfo(id: 5, role: "AXGroup", rect: PixelRect(x: 0, y: 0, width: 400, height: 300)),
        ], truncated: false)

    /// A swept character replaced by markers, so one answer stands for every
    /// code point the template treats alike.
    static func normalize(_ v: JSON, _ ch: Unicode.Scalar) -> JSON {
        let c = String(ch)
        let r = Py.repr([ch])
        let esc = String(String.UnicodeScalarView(r.unicodeScalars.dropFirst().dropLast()))
        let useEscape = !esc.unicodeScalars.elementsEqual(c.unicodeScalars) && !esc.unicodeScalars.contains(ch)
        return v.mapStrings { s in
            var s = s
            if useEscape { s = s.replacingScalars(esc, with: reprSentinel) }
            return s.replacingScalars(c, with: sentinel)
        }
    }

    @Test(arguments: 0..<45) func templatesMatchPythonOnEverySweptCodePoint(_ index: Int) throws {
        let sweeps = f["sweeps"].array
        try #require(sweeps.count == 45)
        let s = sweeps[index]
        let template = s["template"].string!
        let outs = try s["outs"].array.map { try JSON.parse($0.string!) }
        let width = s["width"].int!
        let code = Array(s["code"].string!.unicodeScalars)
        let domain = ParityFixtures.domain
        try #require(code.count == domain.count * width)
        var diffs: [String] = []
        for (i, ch) in domain.enumerated() {
            let want = code[(i * width)..<((i + 1) * width)].reduce(0) { $0 * 64 + Self.alphabet.firstIndex(of: $1)! }
            let line = template.replacingScalars("{}", with: String(ch))
            let r = CommandParser.parseCompatible(line, width: 1280, height: 800, index: 0, elements: Self.sweepTable)
            let got = Self.normalize(project(r, table: Self.sweepTable), ch)
            if got != outs[want] {
                diffs.append(String(format: "U+%04X: ", ch.value) + "swift \(got) python \(outs[want])")
            }
        }
        report("sweep \(Show.text(template)) over \(domain.count) code points", domain.count, diffs)
    }

    @Test func characterTablesAreTheFixturePythons() {
        #expect(f["source"]["unidata"].string == PythonCharacterTables.unicodeVersion)
        // Printable and digits on every swept code point, from its category.
        let domain = ParityFixtures.domain
        let categories = Array(f["categories"].string!.unicodeScalars)
        #expect(categories.count == 2 * domain.count)
        let unprintable: Set<String> = ["Cc", "Cf", "Cs", "Co", "Cn", "Zl", "Zp", "Zs"]
        var diffs: [String] = []
        for (i, ch) in domain.enumerated() {
            let cat = String(String.UnicodeScalarView(categories[(2 * i)..<(2 * i + 2)]))
            let printable = ch == " " || !unprintable.contains(cat)
            if Py.isPrintable(ch) != printable { diffs.append(String(format: "isprintable U+%04X (%@)", ch.value, cat)) }
            if Py.isDigit(ch) != (cat == "Nd") { diffs.append(String(format: "isdigit U+%04X (%@)", ch.value, cat)) }
        }
        // \w, \s and the lowered characters, against the classes the gate data records.
        let classes = ParityFixtures.gate["classes"]
        func ranges(_ v: JSON) -> [UInt32] { v.array.flatMap { [UInt32($0[0].int!), UInt32($0[1].int!)] } }
        if ranges(classes["word"]) != PythonCharacterTables.word { diffs.append("word class") }
        if ranges(classes["space"]) != PythonCharacterTables.space { diffs.append("space class") }
        if ranges(classes["lowered"]) != PythonCharacterTables.lowered { diffs.append("lowered") }
        report("character table", domain.count, diffs)
    }
}
