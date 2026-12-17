// Portions derived from Freefall (MIT). See NOTICE.
import Foundation
import Testing

@testable import AppCore

/// Key codes, the screenshot mapping and input event plans against
/// Freefall's Python answers in `fixtures/lines.json` (`act`). Differences
/// are allowed only where `fixtures/accepted.json` lists the case with its
/// reason, and each listed case is checked for what makes it acceptable.
@Suite struct ActParityTests {
    var act: JSON { ParityFixtures.lines["act"] }

    @Test func keyCodesAndModifierFlagsMatchPython() {
        let codes = act["keys"]["codes"].object
        #expect(codes.count == Keys.table.count)
        for (name, code) in codes {
            #expect(Keys.code(name).map(Int.init) == code.int, "\(name)")
        }
        let flags = act["keys"]["flags"].object
        #expect(flags.count == Keys.modifierFlags.count)
        for (name, flag) in Keys.modifierFlags {
            #expect(flags[name]?.int == Int(flag), "\(name)")
            #expect(Keys.isModifier(name))
        }
    }

    static func mapping(_ m: JSON) -> Mapping? {
        guard case .array(let a) = m else { return nil }
        let d = DisplayGeometry(
            id: UInt32(a[6].int!), x: a[2].double!, y: a[3].double!, widthPt: a[4].double!, heightPt: a[5].double!,
            scale: 1)
        return Mapping(shotW: a[0].int!, shotH: a[1].int!, display: d)
    }

    @Test func mappingsMatchPython() {
        let cases = act["maps"].array
        var diffs: [String] = []
        for c in cases {
            let i = c["in"]
            let m = Self.mapping(i["m"])!
            let (x, y) = (i["a"][0].double!, i["a"][1].double!)
            let got: JSON =
                switch i["op"].string! {
                case "to_global":
                    { (p: (x: Double, y: Double)) in JSON.array([.double(p.x), .double(p.y)]) }(m.toGlobal(x, y))
                case "to_shot":
                    m.toShot(x, y).map { .array([.int($0.x), .int($0.y)]) } ?? .null
                default:
                    { (p: (Double, Double)) in JSON.array([.double(p.0), .double(p.1)]) }(m.scaleDelta(x, y))
                }
            // Python writes -0.0 for a negative zero; compare signs too.
            let signs = zip(got.array, c["out"].array).allSatisfy {
                ($0.double.map { $0.sign } ?? .plus) == ($1.double.map { $0.sign } ?? .plus)
            }
            if got != c["out"] || !signs { diffs.append("\(i)\n  swift  \(got)\n  python \(c["out"])") }
        }
        #expect(cases.count >= 100)
        print("mapping parity: \(cases.count) cases, \(diffs.count) differences")
        #expect(diffs.isEmpty, "\(diffs.prefix(40).joined(separator: "\n"))")
    }

    /// A fixture plan input as an input step; nil for commands without input.
    static func step(_ verb: String, _ a: JSON) -> InputStep? {
        func button() -> String { a["button"].string ?? "left" }
        switch verb {
        case "move": return .move(x: a["x"].double!, y: a["y"].double!)
        case "click": return .click(x: a["x"].double!, y: a["y"].double!, button: button(), count: a["count"].int ?? 1)
        case "double": return .click(x: a["x"].double!, y: a["y"].double!, button: button(), count: 2)
        case "drag": return .drag(x1: a["x1"].double!, y1: a["y1"].double!, x2: a["x2"].double!, y2: a["y2"].double!)
        case "scroll": return .scroll(x: a["x"].double!, y: a["y"].double!, dx: a["dx"].double!, dy: a["dy"].double!)
        case "type": return .type(a["text"].string!)
        case "press": return .press(a["keys"].array.map { $0.string! })
        case "hold": return a["key"].string == "mouse" ? .holdMouse(button: button()) : .holdKey(a["key"].string!)
        case "release":
            switch a["key"].string! {
            case "mouse": return .releaseMouse
            case "all": return .releaseAll
            case let k: return .releaseKey(k)
            }
        case "wait": return .sleep(milliseconds: a["ms"].int!)
        default: return nil
        }
    }

    static func event(_ e: OSEvent) -> JSON {
        func opt(_ v: Double?) -> JSON { v.map(JSON.double) ?? .null }
        return .array([
            .string(e.kind.rawValue), opt(e.x), opt(e.y), .string(e.button), .int(e.clickState),
            e.keyCode.map { .int(Int($0)) } ?? .null, e.key.map(JSON.string) ?? .null, .int(Int(e.flags)),
            e.text.map(JSON.string) ?? .null, .int(e.dx), .int(e.dy), .int(e.ms),
        ])
    }

    static func planOutput(_ i: JSON) -> JSON {
        var held = HeldState(keys: i["held"][0].array.map { $0.string! }, button: i["held"][1].string)
        let m = mapping(i["m"])
        let verb = i["verb"].string!
        var out: [String: JSON]
        do throws(EventPlanner.PlanError) {
            let evs: [OSEvent]
            if verb == "<release_all>" {
                evs = try EventPlanner.releaseAll(&held)
            } else if let s = step(verb, i["args"]) {
                evs = try EventPlanner.plan(s, mapping: m, held: &held)
            } else {
                evs = []
            }
            out = ["events": .array(evs.map(event)), "desc": .array(evs.map { .string($0.describe) })]
        } catch .noMapping {
            out = ["error": .string("ValueError"), "message": .string("pointer command without a frame mapping")]
        } catch {
            out = ["error": .string("invalid")]
        }
        out["held"] = .array([
            .array(held.keys.map(JSON.string)), held.button.map(JSON.string) ?? .null, .int(Int(held.flags)),
            .string(held.describe),
        ])
        return .object(out)
    }

    @Test func eventPlansMatchPython() {
        let cases = act["plans"].array
        let accepted = ParityFixtures.accepted["act.plans"].array
        var diffs: [String] = []
        var acceptedSeen = 0
        for c in cases {
            let got = Self.planOutput(c["in"])
            if got == c["out"] { continue }
            if let entry = accepted.first(where: { $0["in"] == c["in"] }) {
                acceptedSeen += 1
                // Only accepted as a smaller chunking of the same typed text.
                let typed = { (o: JSON) in o["events"].array.compactMap { $0[8].string }.joined() }
                let chunks = got["events"].array.compactMap { $0[8].string }
                #expect(entry["reason"].string?.isEmpty == false)
                #expect(typed(got) == typed(c["out"]), "accepted case types other text")
                #expect(chunks.allSatisfy { $0.utf16.count <= EventPlanner.typeChunkUnits })
                continue
            }
            diffs.append("\(c["in"])\n  swift  \(got)\n  python \(c["out"])")
        }
        #expect(cases.count >= 200)
        // Every accepted entry is a fixture case that still differs.
        #expect(acceptedSeen == accepted.count, "accepted.json lists cases that match or are missing")
        print("event plan parity: \(cases.count) cases, \(diffs.count) differences, \(acceptedSeen) accepted")
        #expect(diffs.isEmpty, "\(diffs.prefix(40).joined(separator: "\n"))")
    }
}

/// The `act` cases that belong to the element table, element store, text
/// cleaning, role names and drawing budget ports (`ax`, `stores`, `clean`,
/// `roles`, `budgets`). Their comparisons arrive with those ports; until
/// then this suite only checks that the fixture holds them, so the data is
/// ready.
@Suite struct ElementAndDrawBudgetActParityTests {
    @Test func fixtureHoldsTheElementAndDrawBudgetCases() {
        let act = ParityFixtures.lines["act"]
        #expect(act["ax"].array.count >= 30)
        #expect(act["stores"].array.count > 0)
        #expect(act["budgets"].array.count > 0)
        #expect(act["roles"].array.count > 0)
        #expect(act["clean"].string?.unicodeScalars.count == ParityFixtures.domain.count)
    }
}
