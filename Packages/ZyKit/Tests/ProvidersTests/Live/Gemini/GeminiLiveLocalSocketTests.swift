import AppCore
import Foundation
import Network
import Synchronization
import Testing
import TestSupport

@testable import Providers

/// A WebSocket server on 127.0.0.1 that plays the Gemini Live side: it
/// records the upgrade's path and headers and every text message, and
/// `script` decides what to send back for each message.
final class GeminiLocalSocketServer: Sendable {
    enum Reply: Sendable {
        case text(String)
        case close(code: UInt16, reason: String)
    }

    private struct State {
        var headers: [String: String] = [:]
        var received: [String] = []
        var connections: [NWConnection] = []
    }

    private let queue = DispatchQueue(label: "gemini-local-socket")
    private let listener: NWListener
    private final class Box: Sendable {
        let state = Mutex(State())
    }

    private let box = Box()
    private let script: @Sendable (String) -> [Reply]

    init(script: @escaping @Sendable (String) -> [Reply]) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let socket = NWProtocolWebSocket.Options()
        socket.autoReplyPing = true
        let box = box
        socket.setClientRequestHandler(queue) { _, headers in
            box.state.withLock { s in
                for (name, value) in headers { s.headers[name.lowercased()] = value }
            }
            return NWProtocolWebSocket.Response(status: .accept, subprotocol: nil)
        }
        parameters.defaultProtocolStack.applicationProtocols.insert(socket, at: 0)
        listener = try NWListener(using: parameters)
        self.script = script
    }

    var headers: [String: String] { box.state.withLock { $0.headers } }
    var received: [String] { box.state.withLock { $0.received } }

    func start() async throws -> UInt16 {
        let started = Mutex(false)
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<UInt16, any Error>) in
            listener.stateUpdateHandler = { [listener] update in
                let first = started.withLock {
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

    func stop() {
        listener.cancel()
        for connection in box.state.withLock({ $0.connections }) { connection.cancel() }
    }

    private func accept(_ connection: NWConnection) {
        box.state.withLock { $0.connections.append(connection) }
        connection.start(queue: queue)
        receive(connection)
    }

    private func receive(_ connection: NWConnection) {
        connection.receiveMessage { [weak self] data, context, _, error in
            guard let self, error == nil else { return }
            let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            if metadata?.opcode == .close { return }
            if let data, metadata?.opcode == .text {
                let text = String(decoding: data, as: UTF8.self)
                box.state.withLock { $0.received.append(text) }
                for reply in script(text) { send(reply, on: connection) }
            }
            receive(connection)
        }
    }

    private func send(_ reply: Reply, on connection: NWConnection) {
        switch reply {
        case .text(let text):
            let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
            let context = NWConnection.ContentContext(identifier: "text", metadata: [metadata])
            connection.send(content: Data(text.utf8), contentContext: context, isComplete: true, completion: .idempotent)
        case .close(let code, let reason):
            let metadata = NWProtocolWebSocket.Metadata(opcode: .close)
            metadata.closeCode = (try? NWProtocolWebSocket.CloseCode(rawValue: code)) ?? .protocolCode(.policyViolation)
            let context = NWConnection.ContentContext(identifier: "close", metadata: [metadata])
            connection.send(content: Data(reason.utf8), contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
        }
    }
}

/// The real network path for the live socket (`URLSessionWire` turning the
/// cleared request into a WebSocket) against a local server: the address,
/// the key header, messages both ways, and a close code from the server.
@Suite(.serialized) struct GeminiLiveLocalSocketTests {
    @Test func aSessionRunsOverARealSocketUntilTheServerRefusesTheKey() async throws {
        let server = try GeminiLocalSocketServer { text in
            if text.hasPrefix("{\"setup\"") {
                return [
                    .text("{\"setupComplete\":{}}"),
                    .text(geminiToolCall(id: "call-1", name: "find", args: "{\"target\":\"OK button\"}")),
                ]
            }
            if text.hasPrefix("{\"toolResponse\"") {
                return [.close(code: 1008, reason: "API key not valid. Please pass a valid API key.")]
            }
            return []
        }
        let port = try await server.start()
        defer { server.stop() }

        var local = vendor("gemini")
        local.baseURL = try ServiceAddress("http://127.0.0.1:\(port)/v1beta")
        let consents = settingsConsents()
        let transport = ProviderTransport(
            consents: consents, credentials: FakeCredentials(["gemini": geminiTestKey]), wire: URLSessionWire())
        let backend = try GeminiLiveBackend(vendor: local, transport: transport)
        consents.grant(backend.consentScope)
        let log = GeminiEventLog(backend.events)

        try await backend.connect(instructions: "Operate the Mac.", tools: GeminiLiveRig.tools)
        #expect(server.headers["x-goog-api-key"] == geminiTestKey)
        #expect(await log.until { !$0.isEmpty })
        let call = try #require(log.toolCalls.first)
        #expect(call == ToolCall(id: "call-1", name: "find", arguments: .object(["target": .string("OK button")])))
        try await backend.send(audio: Data(count: 1280))
        try await backend.reply(to: call, .object(["found": .bool(true)]))

        #expect(await log.untilEnded())
        #expect((log.error as? ProviderError)?.kind == .unauthorized, "\(String(describing: log.error))")
        let kinds = server.received.compactMap { text -> String? in
            guard let object = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)).objectValue else { return nil }
            return object.keys.first
        }
        #expect(kinds == ["setup", "realtimeInput", "toolResponse"])
        #expect(server.received.first?.contains("\"models/gemini-live-1\"") == true)
    }

    @Test func theUpgradeGoesToTheBidiPath() async throws {
        let server = try GeminiLocalSocketServer { text in
            text.hasPrefix("{\"setup\"") ? [.text("{\"setupComplete\":{}}")] : []
        }
        let port = try await server.start()
        defer { server.stop() }
        var local = vendor("gemini")
        local.baseURL = try ServiceAddress("http://127.0.0.1:\(port)/v1beta")
        let consents = settingsConsents()
        let wire = PathRecordingWire(inner: URLSessionWire())
        let transport = ProviderTransport(consents: consents, credentials: FakeCredentials(["gemini": geminiTestKey]), wire: wire)
        let backend = try GeminiLiveBackend(vendor: local, transport: transport)
        consents.grant(backend.consentScope)
        try await backend.connect(instructions: "", tools: [])
        #expect(
            wire.urls == ["ws://127.0.0.1:\(port)/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"])
        await backend.close()
    }
}

/// Passes sockets through and records the cleared addresses.
final class PathRecordingWire: NetworkWire {
    let inner: URLSessionWire
    private let seen = Mutex<[String]>([])

    init(inner: URLSessionWire) {
        self.inner = inner
    }

    var urls: [String] { seen.withLock { $0 } }

    func open(_ request: ClearedRequest) async throws -> WireResponse {
        try await inner.open(request)
    }

    func openSocket(_ request: ClearedRequest) async throws -> any SocketConnection {
        seen.withLock { $0.append(request.urlRequest.url?.absoluteString ?? "") }
        return try await inner.openSocket(request)
    }
}
