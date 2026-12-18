import Foundation

/// One line of the local log: when, what kind of event, and its fields.
public struct LogEntry: Hashable, Sendable {
    public var time: Date
    /// What happened, a fixed identifier such as `task_end` or `command`.
    public var kind: String
    public var fields: [String: LogValue]

    public init(time: Date, kind: String, fields: [String: LogValue] = [:]) {
        self.time = time
        self.kind = kind
        self.fields = fields
    }

    /// The entry as one JSON line (with the newline). Field names that are
    /// not plain identifiers are dropped, codes are checked, and a kind
    /// that is not an identifier is written as `redacted`.
    public var line: String {
        var out = "{\"t\":\"\(Self.timestamp(time))\",\"kind\":\"\(LogSafety.fieldName(kind) ?? LogValue.redacted)\""
        for name in fields.keys.sorted() {
            guard let safe = LogSafety.fieldName(name), safe != "t", safe != "kind", let value = fields[name] else {
                continue
            }
            out += ",\"\(safe)\":\(value.json)"
        }
        return out + "}\n"
    }

    /// UTC time with milliseconds, for example `2026-12-18T09:30:00.125Z`.
    static func timestamp(_ date: Date) -> String {
        let ms = Int64((date.timeIntervalSince1970 * 1000).rounded(.down))
        var t = time_t(ms / 1000)
        var parts = tm()
        gmtime_r(&t, &parts)
        return String(
            format: "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ", Int(parts.tm_year) + 1900, Int(parts.tm_mon) + 1,
            Int(parts.tm_mday), Int(parts.tm_hour), Int(parts.tm_min), Int(parts.tm_sec), Int(ms % 1000))
    }
}

/// Where log entries go: `FileLog` in the app, a memory sink in tests.
public protocol LogSink: Sendable {
    func write(_ entry: LogEntry) async
}
