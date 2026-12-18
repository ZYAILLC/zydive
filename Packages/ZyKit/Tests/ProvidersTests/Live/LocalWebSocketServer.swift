import Foundation
import Network
import Synchronization

/// A WebSocket server on 127.0.0.1 for tests of the real socket path. It
/// records the handshake headers and every text message, answers each
/// message with whatever `reply` returns, can push messages and can drop
/// every connection (a server going away).
final class LocalWebSocketServer: Sendable {
    /// Handshake headers, filled from the protocol's own queue.
    private final class HeaderLog: Sendable {
        let all = Mutex<[[String: String]]>([])
    }

    private struct State {
        var received: [String] = []
        var connections: [NWConnection] = []
        var closed = 0
    }

    private let queue = DispatchQueue(label: "local-websocket-server")
    private let listener: NWListener
    private let state = Mutex(State())
    private let headerLog = HeaderLog()
    /// Messages to send when a connection opens.
    private let greeting: [String]
    private let reply: @Sendable (String) -> [String]

    init(greeting: [String] = [], reply: @escaping @Sendable (String) -> [String] = { _ in [] }) throws {
        self.greeting = greeting
        self.reply = reply
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let options = NWProtocolWebSocket.Options()
        options.autoReplyPing = true
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        let log = headerLog
        options.setClientRequestHandler(queue) { _, headers in
            var map: [String: String] = [:]
            for header in headers { map[header.name.lowercased()] = header.value }
            log.all.withLock { $0.append(map) }
            return NWProtocolWebSocket.Response(status: .accept, subprotocol: nil)
        }
        listener = try NWListener(using: parameters)
    }

    var handshakeHeaders: [[String: String]] { headerLog.all.withLock { $0 } }
    var received: [String] { state.withLock { $0.received } }
    var connectionCount: Int { state.withLock { $0.connections.count } }
    var closedCount: Int { state.withLock { $0.closed } }

    func start() async throws -> UInt16 {
        let started = Mutex(false)
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<UInt16, any Error>) in
            listener.stateUpdateHandler = { [listener] update in
                switch update {
                case .ready:
                    if started.withLock({ s in defer { s = true }; return !s }) { c.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let error):
                    if started.withLock({ s in defer { s = true }; return !s }) { c.resume(throwing: error) }
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener.cancel()
        for c in state.withLock({ $0.connections }) { c.cancel() }
    }

    /// Sends `text` on the newest connection.
    func push(_ text: String) {
        guard let connection = state.withLock({ $0.connections.last }) else { return }
        send(text, on: connection)
    }

    /// Drops every open connection without a closing handshake.
    func dropAll() {
        for c in state.withLock({ $0.connections }) { c.forceCancel() }
    }

    private func accept(_ connection: NWConnection) {
        state.withLock { $0.connections.append(connection) }
        connection.stateUpdateHandler = { [weak self, connection] update in
            switch update {
            case .ready:
                guard let self else { return }
                for g in self.greeting { self.send(g, on: connection) }
                self.receive(on: connection)
            case .cancelled, .failed:
                self?.state.withLock { $0.closed += 1 }
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if error != nil {
                connection.cancel()
                return
            }
            if let data, !data.isEmpty {
                let text = String(decoding: data, as: UTF8.self)
                self.state.withLock { $0.received.append(text) }
                for answer in self.reply(text) { self.send(answer, on: connection) }
            }
            self.receive(on: connection)
        }
    }

    private func send(_ text: String, on connection: NWConnection) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "text", metadata: [metadata])
        connection.send(content: Data(text.utf8), contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
    }
}
