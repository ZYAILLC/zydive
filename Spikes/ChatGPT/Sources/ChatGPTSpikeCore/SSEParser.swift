import Foundation

/// One server-sent event.
public struct SSEEvent: Sendable, Equatable {
    public var event: String?
    public var data: String
}

/// Incremental server-sent-events parser.
///
/// Feed raw bytes in whatever pieces the network delivers. Lines are split on
/// `\n`, `\r\n` or `\r` (also when `\r` and `\n` arrive in different chunks),
/// bytes are buffered so a UTF-8 character split across chunks is decoded only
/// once complete, and several `data:` lines of one event are joined with `\n`.
public struct SSEParser: Sendable {
    private var line: [UInt8] = []
    private var lastWasCR = false
    private var eventName: String?
    private var dataLines: [String] = []
    private var hasData = false

    public init() {}

    public mutating func feed<S: Sequence>(_ bytes: S) -> [SSEEvent] where S.Element == UInt8 {
        var out: [SSEEvent] = []
        for b in bytes {
            if lastWasCR {
                lastWasCR = false
                if b == 0x0A { continue } // the \n of a \r\n pair
            }
            if b == 0x0D {
                lastWasCR = true
                if let e = endLine() { out.append(e) }
            } else if b == 0x0A {
                if let e = endLine() { out.append(e) }
            } else {
                line.append(b)
            }
        }
        return out
    }

    /// Call when the stream ends. A trailing event without a blank line is
    /// discarded, as the SSE specification requires.
    public mutating func finish() -> [SSEEvent] {
        line.removeAll()
        dataLines.removeAll()
        hasData = false
        eventName = nil
        return []
    }

    private mutating func endLine() -> SSEEvent? {
        defer { line.removeAll(keepingCapacity: true) }
        if line.isEmpty {
            // Per the SSE spec an event without any data line is not dispatched.
            defer {
                eventName = nil
                dataLines.removeAll()
                hasData = false
            }
            guard hasData else { return nil }
            return SSEEvent(event: eventName, data: dataLines.joined(separator: "\n"))
        }
        if line.first == 0x3A { return nil } // ":" comment
        let text = String(decoding: line, as: UTF8.self)
        let field: Substring
        var value: Substring
        if let colon = text.firstIndex(of: ":") {
            field = text[..<colon]
            value = text[text.index(after: colon)...]
            if value.first == " " { value = value.dropFirst() }
        } else {
            field = Substring(text)
            value = ""
        }
        switch field {
        case "event": eventName = String(value)
        case "data":
            dataLines.append(String(value))
            hasData = true
        default: break // id, retry and unknown fields are not needed here
        }
        return nil
    }
}

/// Splits streamed model text into complete lines.
public struct TextLineSplitter: Sendable {
    private var buffer = ""
    public init() {}

    public mutating func feed(_ text: String) -> [String] {
        buffer += text
        var lines: [String] = []
        while let nl = buffer.firstIndex(where: { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }) {
            lines.append(String(buffer[..<nl]))
            buffer = String(buffer[buffer.index(after: nl)...])
        }
        return lines
    }

    /// The unterminated tail, returned once the stream has completed.
    public mutating func flush() -> String? {
        defer { buffer = "" }
        return buffer.isEmpty ? nil : buffer
    }
}
