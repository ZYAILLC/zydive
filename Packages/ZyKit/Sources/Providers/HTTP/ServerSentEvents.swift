import Foundation

/// One server-sent event.
public struct ServerSentEvent: Sendable, Equatable {
    public var event: String?
    public var data: String
    public var id: String?

    public init(event: String? = nil, data: String, id: String? = nil) {
        self.event = event
        self.data = data
        self.id = id
    }
}

/// Incremental server-sent-events parser (WHATWG HTML, "event stream interpretation").
///
/// Feed raw bytes in whatever pieces the network delivers. Lines end at `\n`,
/// `\r\n` or `\r` (also when `\r` and `\n` arrive in different chunks); bytes
/// are buffered so a UTF-8 character split across chunks is decoded only once
/// complete; several `data:` lines of one event are joined with `\n`. An event
/// is dispatched at its terminating blank line only, so an event cut off by
/// the end of the stream is dropped and there is nothing to flush.
public struct ServerSentEventParser: Sendable {
    private var line: [UInt8] = []
    private var lastWasCR = false
    private var sawFirstLine = false
    private var eventName: String?
    private var dataLines: [String] = []
    private var hasData = false
    private var lastEventID: String?

    public init() {}

    public mutating func feed<S: Sequence>(_ bytes: S) -> [ServerSentEvent] where S.Element == UInt8 {
        var out: [ServerSentEvent] = []
        for b in bytes {
            if lastWasCR {
                lastWasCR = false
                if b == 0x0A { continue }  // the \n of a \r\n pair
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

    private mutating func endLine() -> ServerSentEvent? {
        defer {
            line.removeAll(keepingCapacity: true)
            sawFirstLine = true
        }
        if !sawFirstLine, line.starts(with: [0xEF, 0xBB, 0xBF]) {
            line.removeFirst(3)  // a byte order mark before the first line is ignored
        }
        if line.isEmpty {
            defer {
                eventName = nil
                dataLines.removeAll()
                hasData = false
            }
            // An event without any data line is not dispatched.
            guard hasData else { return nil }
            return ServerSentEvent(event: eventName, data: dataLines.joined(separator: "\n"), id: lastEventID)
        }
        if line.first == 0x3A { return nil }  // ":" comment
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
        case "event":
            eventName = String(value)
        case "data":
            dataLines.append(String(value))
            hasData = true
        case "id":
            if !value.contains("\u{0}") { lastEventID = String(value) }
        default:
            break  // retry and unknown fields are not used
        }
        return nil
    }
}
