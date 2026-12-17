import Foundation

/// A JSON value from the FixtureApp log.
public enum FixtureValue: Hashable, Sendable, Decodable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([FixtureValue])
    case object([String: FixtureValue])
    case null

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let b = try? c.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? c.decode(Double.self) {
            self = .number(n)
        } else if let s = try? c.decode(String.self) {
            self = .string(s)
        } else if let a = try? c.decode([FixtureValue].self) {
            self = .array(a)
        } else {
            self = .object(try c.decode([String: FixtureValue].self))
        }
    }

    public var string: String? { if case .string(let s) = self { s } else { nil } }
    public var number: Double? { if case .number(let n) = self { n } else { nil } }
    public var int: Int? { number.flatMap { $0 == $0.rounded() ? Int($0) : nil } }
    public var bool: Bool? { if case .bool(let b) = self { b } else { nil } }
    public var array: [FixtureValue]? { if case .array(let a) = self { a } else { nil } }
}

/// One line of the FixtureApp action log.
///
/// FixtureApp appends one JSON object per line to the file named by the
/// `ZY_FIXTURE_LOG` environment variable. Every object has `seq` (counts up
/// from 1 per launch), `time` (seconds since launch), `kind` (for example
/// `search.submitted`, `input.mouseDown`) and `lang` (`en` or `zh-Hans`),
/// plus fields that depend on the kind.
public struct FixtureLogEntry: Sendable {
    public let seq: Int
    public let time: Double
    public let kind: String
    public let language: String?
    public let fields: [String: FixtureValue]

    public subscript(_ key: String) -> FixtureValue? { fields[key] }

    /// Parses one log line; nil when it is not a complete entry (for example
    /// a line still being written).
    public init?(line: Substring) {
        guard let data = line.data(using: .utf8),
            let object = try? JSONDecoder().decode([String: FixtureValue].self, from: data),
            let seq = object["seq"]?.int, let time = object["time"]?.number, let kind = object["kind"]?.string
        else { return nil }
        self.seq = seq
        self.time = time
        self.kind = kind
        self.language = object["lang"]?.string
        self.fields = object
    }

    /// Every complete entry of a log file, in order. A missing file has no entries.
    public static func read(_ url: URL) -> [FixtureLogEntry] {
        guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else { return [] }
        // Only lines that end with a newline are complete.
        let complete = text.hasSuffix("\n") ? Substring(text) : text[..<(text.lastIndex(of: "\n") ?? text.startIndex)]
        return complete.split(separator: "\n").compactMap(FixtureLogEntry.init(line:))
    }
}
