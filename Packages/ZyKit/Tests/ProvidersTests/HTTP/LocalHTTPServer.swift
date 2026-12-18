import Foundation
import Network
import Synchronization

/// A small HTTP/1.1 server on 127.0.0.1 for tests of the real network
/// path. It answers each request with a scripted reply sent as chunked
/// pieces (with pauses, or held open until the client goes away), keeps
/// connections alive between requests, and records every request and every
/// connection it saw, including when the client closed it.
final class LocalHTTPServer: Sendable {
    struct Request: Sendable {
        var method: String
        var path: String
        var headers: [String: String]
        var body: Data
        /// Which connection carried it (0, 1, ... in accept order).
        var connection: Int
    }

    enum Part: Sendable {
        /// Sent as one chunk.
        case bytes(Data)
        /// Wait before the next part.
        case pause(Double)
        /// Send nothing more and keep the connection open until the client closes it.
        case hold
        /// Close the connection at once (a server that drops the request).
        case drop
    }

    struct Reply: Sendable {
        var status: Int
        var headers: [String: String] = [:]
        var parts: [Part]
        /// False: send nothing at all, not even the status line, until the client goes away.
        var sendsHead = true

        static func sse(_ text: String, pieces: Int = 1) -> Reply {
            let bytes = Array(text.utf8)
            let size = max(1, (bytes.count + pieces - 1) / pieces)
            var parts: [Part] = []
            var i = 0
            while i < bytes.count {
                parts.append(.bytes(Data(bytes[i..<min(i + size, bytes.count)])))
                i += size
            }
            return Reply(status: 200, headers: ["Content-Type": "text/event-stream"], parts: parts)
        }
    }

    struct Connection: Sendable {
        var openedAt: ContinuousClock.Instant
        var closedAt: ContinuousClock.Instant?
    }

    private struct State {
        var requests: [Request] = []
        var connections: [Connection] = []
    }

    private let queue = DispatchQueue(label: "local-http-server")
    private let listener: NWListener
    private let state = Mutex(State())
    private let handler: @Sendable (Request) -> Reply

    init(handler: @escaping @Sendable (Request) -> Reply) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
        self.handler = handler
    }

    /// Starts listening; returns the port.
    func start() async throws -> UInt16 {
        let started = Mutex(false)
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<UInt16, any Error>) in
            listener.stateUpdateHandler = { [listener] update in
                let first: Bool = started.withLock {
                    defer { $0 = true }
                    return !$0
                }
                switch update {
                case .ready where first: c.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error) where first: c.resume(throwing: error)
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }

    var requests: [Request] { state.withLock { $0.requests } }
    var connections: [Connection] { state.withLock { $0.connections } }

    /// Waits up to `timeout` seconds for connection `index` to be closed by
    /// the client; returns how long after `since` that happened, or nil.
    func waitForClose(_ index: Int, since: ContinuousClock.Instant, timeout: Double = 3) async -> Duration? {
        let deadline = ContinuousClock.now + .seconds(timeout)
        while ContinuousClock.now < deadline {
            if let closed = state.withLock({ $0.connections.indices.contains(index) ? $0.connections[index].closedAt : nil }) {
                return closed - since
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return nil
    }

    /// Waits up to `timeout` seconds until `count` requests arrived.
    func waitForRequests(_ count: Int, timeout: Double = 3) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(timeout)
        while ContinuousClock.now < deadline {
            if state.withLock({ $0.requests.count }) >= count { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    // MARK: connections

    private func accept(_ connection: NWConnection) {
        let index = state.withLock { s -> Int in
            s.connections.append(Connection(openedAt: .now))
            return s.connections.count - 1
        }
        let session = Session(index: index, connection: connection)
        connection.start(queue: queue)
        receive(session)
    }

    /// Per-connection state; touched on `queue` only.
    private final class Session: @unchecked Sendable {
        let index: Int
        let connection: NWConnection
        var buffer = Data()
        var replying = false
        var closed = false
        init(index: Int, connection: NWConnection) {
            self.index = index
            self.connection = connection
        }
    }

    private func receive(_ session: Session) {
        session.connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, error in
            guard let self else { return }
            if let data { session.buffer.append(data) }
            if complete || error != nil {
                self.closed(session)
                return
            }
            self.serveIfReady(session)
            self.receive(session)
        }
    }

    private func closed(_ session: Session) {
        guard !session.closed else { return }
        session.closed = true
        state.withLock { $0.connections[session.index].closedAt = .now }
        session.connection.cancel()
    }

    private func serveIfReady(_ session: Session) {
        guard !session.replying, !session.closed,
            let end = session.buffer.range(of: Data("\r\n\r\n".utf8))
        else { return }
        let head = String(decoding: session.buffer[..<end.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = end.upperBound
        guard session.buffer.count - bodyStart >= length else { return }
        let body = Data(session.buffer[bodyStart..<(bodyStart + length)])
        session.buffer = Data(session.buffer[(bodyStart + length)...])
        let request = Request(
            method: requestLine.first.map(String.init) ?? "", path: requestLine.count > 1 ? String(requestLine[1]) : "",
            headers: headers, body: body, connection: session.index)
        state.withLock { $0.requests.append(request) }
        session.replying = true
        let reply = handler(request)
        guard reply.sendsHead else { return }  // never answers; the client must give up
        var text = "HTTP/1.1 \(reply.status) Status\r\nTransfer-Encoding: chunked\r\nConnection: keep-alive\r\n"
        for (name, value) in reply.headers { text += "\(name): \(value)\r\n" }
        text += "\r\n"
        send(session, Data(text.utf8)) { [weak self] in self?.sendParts(session, reply.parts[...]) }
    }

    private func sendParts(_ session: Session, _ parts: ArraySlice<Part>) {
        guard !session.closed else { return }
        guard let part = parts.first else {
            send(session, Data("0\r\n\r\n".utf8)) { [weak self] in
                session.replying = false
                self?.serveIfReady(session)
            }
            return
        }
        let rest = parts.dropFirst()
        switch part {
        case .bytes(let data):
            var chunk = Data(String(data.count, radix: 16).utf8) + Data("\r\n".utf8)
            chunk.append(data)
            chunk.append(Data("\r\n".utf8))
            send(session, chunk) { [weak self] in self?.sendParts(session, rest) }
        case .pause(let seconds):
            queue.asyncAfter(deadline: .now() + seconds) { [weak self] in self?.sendParts(session, rest) }
        case .hold:
            break
        case .drop:
            session.connection.cancel()
        }
    }

    private func send(_ session: Session, _ data: Data, then next: @escaping @Sendable () -> Void) {
        session.connection.send(content: data, completion: .contentProcessed { error in
            if error == nil { next() }
        })
    }
}
