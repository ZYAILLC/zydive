// Portions derived from Freefall (MIT). See NOTICE.
@testable import AppCore
import Foundation
import TestSupport

/// A JSON value as the parity fixtures hold it. Strings compare by Unicode
/// scalars (Swift's `String ==` would also accept canonically equivalent
/// text, which Python does not); numbers compare by value.
indirect enum JSON: Sendable, CustomStringConvertible {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSON])
    case object([String: JSON])

    init(any value: Any) {
        switch value {
        case is NSNull:
            self = .null
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() {
                self = .bool(n.boolValue)
            } else if CFNumberIsFloatType(n) {
                self = .double(n.doubleValue)
            } else {
                self = .int(n.intValue)
            }
        case let s as String:
            self = .string(s)
        case let a as [Any]:
            self = .array(a.map(JSON.init(any:)))
        case let o as [String: Any]:
            self = .object(o.mapValues(JSON.init(any:)))
        default:
            self = .null
        }
    }

    static func parse(_ data: Data) throws -> JSON {
        JSON(any: try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]))
    }

    static func parse(_ text: String) throws -> JSON { try parse(Data(text.utf8)) }

    subscript(_ key: String) -> JSON {
        if case .object(let o) = self { return o[key] ?? .null }
        return .null
    }

    subscript(_ i: Int) -> JSON {
        if case .array(let a) = self, i < a.count { return a[i] }
        return .null
    }

    var array: [JSON] {
        if case .array(let a) = self { return a }
        return []
    }

    var object: [String: JSON] {
        if case .object(let o) = self { return o }
        return [:]
    }

    var string: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    var int: Int? {
        switch self {
        case .int(let i): i
        case .double(let d) where d == d.rounded() && abs(d) < 1e15: Int(d)
        default: nil
        }
    }

    var double: Double? {
        switch self {
        case .int(let i): Double(i)
        case .double(let d): d
        default: nil
        }
    }

    var bool: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    var description: String {
        switch self {
        case .null: "null"
        case .bool(let b): b ? "true" : "false"
        case .int(let i): String(i)
        case .double(let d): String(d)
        case .string(let s): Show.text(s)
        case .array(let a): "[" + a.map(\.description).joined(separator: ", ") + "]"
        case .object(let o):
            "{" + o.keys.sorted().map { "\($0): \(o[$0]!.description)" }.joined(separator: ", ") + "}"
        }
    }

    /// Every string in the value transformed.
    func mapStrings(_ f: (String) -> String) -> JSON {
        switch self {
        case .string(let s): .string(f(s))
        case .array(let a): .array(a.map { $0.mapStrings(f) })
        case .object(let o): .object(o.mapValues { $0.mapStrings(f) })
        default: self
        }
    }
}

extension JSON: Equatable {
    static func == (a: JSON, b: JSON) -> Bool {
        switch (a, b) {
        case (.null, .null): true
        case (.bool(let x), .bool(let y)): x == y
        case (.string(let x), .string(let y)): x.unicodeScalars.elementsEqual(y.unicodeScalars)
        case (.array(let x), .array(let y)): x == y
        case (.object(let x), .object(let y)):
            x.count == y.count && x.allSatisfy { k, v in y[k].map { $0 == v } ?? false }
        default:
            if let x = a.double, let y = b.double, !(a.bool != nil || b.bool != nil) { x == y } else { false }
        }
    }
}

enum Show {
    /// A readable, unambiguous rendering of a string for failure messages.
    static func text(_ s: String) -> String {
        var out = "\""
        for c in s.unicodeScalars {
            switch c {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            default:
                if c.value < 0x20 || c.value == 0x7F || (c.value >= 0x80 && !c.properties.isAlphabetic) {
                    out += String(format: "\\u{%X}", c.value)
                } else {
                    out.unicodeScalars.append(c)
                }
            }
        }
        return out + "\""
    }
}

extension String {
    /// Every occurrence of `target` replaced, comparing Unicode scalars
    /// exactly (as Python's `str.replace`).
    func replacingScalars(_ target: String, with replacement: String) -> String {
        let s = Array(unicodeScalars), t = Array(target.unicodeScalars)
        guard !t.isEmpty, s.count >= t.count else { return self }
        var out = String.UnicodeScalarView()
        var i = 0
        while i < s.count {
            if i + t.count <= s.count, s[i..<(i + t.count)].elementsEqual(t) {
                out.append(contentsOf: replacement.unicodeScalars)
                i += t.count
            } else {
                out.append(s[i])
                i += 1
            }
        }
        return String(out)
    }

    /// The first `n` Unicode scalars.
    func scalarPrefix(_ n: Int) -> String {
        var out = String.UnicodeScalarView()
        out.append(contentsOf: unicodeScalars.prefix(n))
        return String(out)
    }
}

/// The parity fixtures, loaded once per test process.
enum ParityFixtures {
    static let bundle = Bundle.module

    static func load(_ name: String) -> JSON {
        do {
            return try JSON.parse(Fixtures.data(name, in: bundle))
        } catch {
            fatalError("cannot load fixture \(name): \(error)")
        }
    }

    static let lines: JSON = load("lines.json")
    static let gate: JSON = load("gate.json")
    static let accepted: JSON = load("accepted.json")

    /// The element tables of `lines.json`, as the parser takes them.
    static let tables: [ElementTable] = lines["tables"].array.map(elementTable)

    /// The swept code points (`domain` ranges), in order.
    static let domain: [Unicode.Scalar] = lines["domain"].array.flatMap { r -> [Unicode.Scalar] in
        (UInt32(r[0].int!)...UInt32(r[1].int!)).compactMap(Unicode.Scalar.init)
    }

    static func elementTable(_ t: JSON) -> ElementTable {
        var items: [Int: UIElementInfo] = [:]
        for (k, v) in t["items"].object {
            let n = Int(k)!
            items[n] = UIElementInfo(
                id: n, role: v["role"].string ?? "", subrole: v["subrole"].string, title: v["title"].string,
                label: v["label"].string, placeholder: v["placeholder"].string, help: v["help"].string,
                identifier: v["id"].string, value: v["value"].string, ancestor: v["ancestor"].string,
                dialog: v["dialog"].string, layer: v["layer"].string.flatMap(Layer.init(rawValue:)),
                rect: PixelRect(x: v["x"].int ?? 0, y: v["y"].int ?? 0, width: v["w"].int ?? 0, height: v["h"].int ?? 0),
                enabled: v["enabled"].bool ?? true)
        }
        return ElementTable(id: t["table"].string ?? "", frameSeq: 0, items: items, truncated: false)
    }
}

extension WireValue {
    var json: JSON {
        switch self {
        case .bool(let b): .bool(b)
        case .int(let i): .int(i)
        case .string(let s): .string(s)
        case .list(let l): .array(l.map(\.json))
        }
    }
}

/// A parse result in the fixture's shape. An element command's `el` and
/// `table` are checked against `table`, then replaced by the fixture's
/// markers `<el>` and `<table>` (Freefall's args carry the element itself).
func project(_ r: LineResult?, table: ElementTable?) -> JSON {
    switch r {
    case nil:
        return .null
    case .rejected(let x):
        return .object(["rejected": .bool(true), "raw": .string(x.raw), "reason": .string(x.reason), "index": .int(x.index)])
    case .command(let p):
        let (verb, args) = p.command.wire
        var a = args.mapValues(\.json)
        if let n = args["el"], case .int(let number) = n {
            let sameTable = table.map { args["table"] == .string($0.id) && $0[number] != nil } ?? false
            a["element"] = .string(sameTable ? "<el>" : "<element not in the table>")
            a["table"] = .string(sameTable ? "<table>" : "<another table>")
        }
        return .object([
            "verb": .string(verb), "args": .object(a), "raw": .string(p.canonical), "index": .int(p.index),
            "source": p.source.map(JSON.string) ?? .null,
        ])
    }
}
