// Portions derived from Freefall (MIT). See NOTICE.
import Foundation
import Testing

@testable import AppCore

/// Element tables, the element store, text cleaning, role names and the
/// drawing budget against Freefall's Python answers in `fixtures/lines.json`
/// (`act`: `ax`, `stores`, `clean`, `roles`, `budgets`). Any difference fails.
@Suite struct ElementActParityTests {
    var act: JSON { ParityFixtures.lines["act"] }

    func report(_ what: String, _ n: Int, _ diffs: [String], sourceLocation: SourceLocation = #_sourceLocation) {
        print("\(what) parity: \(n) cases, \(diffs.count) differences")
        #expect(
            diffs.isEmpty, "\(diffs.count) differences:\n\(diffs.prefix(40).joined(separator: "\n"))",
            sourceLocation: sourceLocation)
    }

    static func element(_ el: UIElementInfo) -> JSON {
        var o: [String: JSON] = [
            "role": .string(el.role), "x": .int(el.rect.x), "y": .int(el.rect.y), "w": .int(el.rect.width),
            "h": .int(el.rect.height),
        ]
        let texts: [(String, String?)] = [
            ("title", el.title), ("label", el.label), ("placeholder", el.placeholder), ("id", el.identifier),
            ("value", el.value), ("help", el.help), ("ancestor", el.ancestor), ("dialog", el.dialog),
        ]
        for (k, v) in texts { if let v { o[k] = .string(v) } }
        if !el.enabled { o["enabled"] = .bool(false) }
        if let layer = el.layer { o["layer"] = .string(layer.rawValue) }
        return .object(o)
    }

    static func table(_ t: ElementTable) -> JSON {
        .object([
            "table": .string(t.id), "seq": .int(Int(t.frameSeq)), "w": .int(t.width), "h": .int(t.height),
            "trunc": .bool(t.truncated),
            "els": .array(t.ordered.map { .array([.int($0.id), element($0)]) }),
            "lines": .array(t.lines(space: .pixels, limit: 150).map(JSON.string)),
            "grid": .array(t.lines(space: .norm1000, limit: 150).map(JSON.string)),
            "few": .array(t.lines(space: .pixels, limit: 3).map(JSON.string)),
            "state": .string(t.stateText(limit: 40)), "state2": .string(t.stateText(limit: 2)),
        ])
    }

    @Test func elementTablesMatchPython() {
        let cases = act["ax"].array
        var diffs: [String] = []
        for c in cases {
            let payload = c["in"]["d"].any as? [String: Any] ?? [:]
            let got: JSON
            do throws(ElementTableError) {
                got = Self.table(try ElementTableBuilder.parse(payload))
            } catch {
                got = .object(["error": .string(error.description)])
            }
            if got != c["out"] { diffs.append("\(c["in"])\n  swift  \(got)\n  python \(c["out"])") }
        }
        #expect(cases.count >= 30)
        report("element table", cases.count, diffs)
    }

    static func put(_ f: JSON) -> ElementTable {
        var items: [Int: UIElementInfo] = [:]
        var order: [Int] = []
        for e in f["els"].array {
            let n = e[0].int!, v = e[1]
            items[n] = UIElementInfo(
                id: n, role: v["role"].string ?? "",
                rect: PixelRect(x: v["x"].int ?? 0, y: v["y"].int ?? 0, width: v["w"].int ?? 0, height: v["h"].int ?? 0))
            order.append(n)
        }
        return ElementTable(
            id: f["table"].string!, frameSeq: UInt32(f["seq"].int!), items: items, truncated: f["trunc"].bool!,
            width: f["w"].int!, height: f["h"].int!, order: order)
    }

    static func snapshot(_ s: ElementStore) -> JSON {
        let latest: JSON = s.latest.map {
            .array([.string($0.id), .int(Int($0.frameSeq)), .int($0.width), .int($0.height), .int($0.count)])
        } ?? .null
        return .array([latest, .int(s.received)])
    }

    @Test func elementStoresMatchPython() {
        let cases = act["stores"].array
        var diffs: [String] = []
        for c in cases {
            var s = ElementStore()
            var got: [JSON] = []
            for op in c["in"]["ops"].array {
                var r = JSON.null
                switch op[0].string! {
                case "receive":
                    do throws(ElementTableError) {
                        try s.receive(op[1].any as? [String: Any] ?? [:])
                    } catch {
                        r = .string(error.description)
                    }
                case "put": s.put(Self.put(op[1]))
                case "clear": s.clear()
                default: r = s.forFrame(width: op[1].int!, height: op[2].int!).map { .string($0.id) } ?? .null
                }
                got.append(.array([r, Self.snapshot(s)]))
            }
            if JSON.array(got) != c["out"] { diffs.append("\(c["in"])\n  swift  \(got)\n  python \(c["out"])") }
        }
        #expect(cases.count > 0)
        report("element store", cases.count, diffs)
    }

    @Test func drawBudgetsMatchPython() {
        let cases = act["budgets"].array
        var diffs: [String] = []
        for c in cases {
            let i = c["in"]["init"]
            var b = DrawBudget()
            if let v = i["per_turn"].int { b.perTurn = v }
            if let v = i["per_window"].int { b.perWindow = v }
            if let v = i["window_s"].double { b.windowSeconds = v }
            if let v = i["max_kept"].int { b.maxKept = v }
            if let v = i["answers_per_turn"].int { b.answersPerTurn = v }
            var results: [JSON] = []
            for op in c["in"]["ops"].array {
                let args = op[2]
                let id = args["id"].string
                switch op[0].string! {
                case "check":
                    let r = b.check(verb: op[1].string!, id: id, keep: args["keep"].truthy, now: op[3].double!)
                    results.append(r.map(JSON.string) ?? .null)
                case "release":
                    b.release(verb: op[1].string!, id: id, keep: args["keep"].truthy)
                    results.append(.null)
                case "dismissed":
                    b.dismissed(op[1].array.map { $0.string! })
                    results.append(.null)
                case "new_turn":
                    b.newTurn()
                    results.append(.null)
                default:
                    b.cleared()
                    results.append(.null)
                }
            }
            let got = JSON.object([
                "results": .array(results),
                "state": .array([
                    .int(b.turnCount), .int(b.turnAnswers), .array(b.kept.sorted().map(JSON.string)),
                    .int(b.keptAnonymous), .array(b.times.map(JSON.double)),
                ]),
            ])
            if got != c["out"] { diffs.append("\(c["in"])\n  swift  \(got)\n  python \(c["out"])") }
        }
        #expect(cases.count > 0)
        report("draw budget", cases.count, diffs)
    }

    @Test func textCleaningAndRolesMatchPythonOnEverySweptCodePoint() throws {
        let clean = Array(try #require(act["clean"].string).unicodeScalars)
        var roles: [UInt32: String] = [:]
        for r in act["roles"].array { roles[UInt32(r[0].int!)] = r[1].string! }
        let domain = ParityFixtures.domain
        #expect(clean.count == domain.count)
        var diffs: [String] = []
        for (i, ch) in domain.enumerated() {
            var kept = String.UnicodeScalarView()
            kept.append(contentsOf: ["a", ch, "b"])
            let keptText = String(kept)
            let cleaned = ElementTableBuilder.cleanText(keptText)
            let got: Unicode.Scalar =
                switch cleaned.map({ Array($0.unicodeScalars) }) {
                case .some(["a", " ", "b"]): "1"
                case .some(["a", "b"]): "2"
                case .some(let s) where s == Array(kept): "0"
                default: "3"
                }
            if i < clean.count, got != clean[i] {
                diffs.append(String(format: "clean U+%04X: ", ch.value) + "swift \(got) python \(clean[i])")
            }
            var role = String.UnicodeScalarView()
            role.append(contentsOf: ["A", "X", ch, "Z"])
            let want = roles[ch.value] ?? String(String.UnicodeScalarView([ch, "z"]))
            let name = ElementTable.roleName(String(role))
            if !name.unicodeScalars.elementsEqual(want.unicodeScalars) {
                diffs.append(String(format: "role U+%04X: ", ch.value) + "swift \(Show.text(name)) python \(Show.text(want))")
            }
        }
        report("clean text and role", domain.count, diffs)
    }
}

extension JSON {
    /// The value as `JSONSerialization` would return it (numbers keep their
    /// integer, float or boolean type).
    var any: Any {
        switch self {
        case .null: NSNull()
        case .bool(let b): NSNumber(value: b)
        case .int(let i): NSNumber(value: i)
        case .double(let d): NSNumber(value: d)
        case .string(let s): s
        case .array(let a): a.map(\.any)
        case .object(let o): o.mapValues(\.any)
        }
    }

    /// Python truthiness.
    var truthy: Bool {
        switch self {
        case .null: false
        case .bool(let b): b
        case .int(let i): i != 0
        case .double(let d): d != 0
        case .string(let s): !s.isEmpty
        case .array(let a): !a.isEmpty
        case .object(let o): !o.isEmpty
        }
    }
}
