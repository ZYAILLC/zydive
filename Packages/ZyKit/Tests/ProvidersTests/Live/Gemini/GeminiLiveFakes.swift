import AppCore
import Foundation
import Synchronization
import TestSupport

@testable import Providers

/// A WebSocket in memory: records what the backend sends, and plays server
/// messages and closes the test asks for. By default it answers the setup
/// message with `setupComplete` (plus `early` messages before it).
final class GeminiFakeSocket: SocketConnection {
    private struct State {
        var sent: [String] = []
        var closedWith: Int?
        var inbound: [Result<String, any Error>] = []
        var waiter: CheckedContinuation<String, any Error>?
    }

    /// The code recorded when the backend closes the socket itself.
    static let closedByClient = 1000

    private let state = Mutex(State())
    let answersSetup: Bool
    let early: [String]

    init(answersSetup: Bool = true, early: [String] = []) {
        self.answersSetup = answersSetup
        self.early = early
    }

    /// Everything sent, as decoded JSON objects.
    var sent: [[String: JSONValue]] {
        state.withLock { $0.sent }.compactMap {
            try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)).objectValue
        }
    }

    var sentText: [String] { state.withLock { $0.sent } }
    var closedWith: Int? { state.withLock { $0.closedWith } }
    var isClosed: Bool { closedWith != nil }

    /// Messages sent of one kind (`setup`, `realtimeInput`, `toolResponse`, ...).
    func sent(_ kind: String) -> [JSONValue] { sent.compactMap { $0[kind] } }

    func send(_ text: String) async throws {
        let isSetup = try state.withLock { s -> Bool in
            if let code = s.closedWith { throw SocketFailure.closed(code: code) }
            s.sent.append(text)
            return s.sent.count == 1 && text.hasPrefix("{\"setup\"")
        }
        if isSetup, answersSetup {
            for line in early { serve(line) }
            serve("{\"setupComplete\":{}}")
        }
    }

    func receive() async throws -> String {
        try await withCheckedThrowingContinuation { c in
            let ready = state.withLock { s -> Result<String, any Error>? in
                if !s.inbound.isEmpty { return s.inbound.removeFirst() }
                if let code = s.closedWith { return .failure(SocketFailure.closed(code: code)) }
                s.waiter = c
                return nil
            }
            if let ready { c.resume(with: ready) }
        }
    }

    func close() {
        let code = Self.closedByClient
        let waiter = state.withLock { s -> CheckedContinuation<String, any Error>? in
            if s.closedWith == nil { s.closedWith = code }
            defer { s.waiter = nil }
            return s.waiter
        }
        waiter?.resume(throwing: SocketFailure.closed(code: code))
    }

    /// The server sends `json`.
    func serve(_ json: String) {
        push(.success(json))
    }

    /// The connection breaks (`code`, `reason`), as the server or network
    /// would; with `status`, as a refused upgrade.
    func drop(code: Int = 1006, reason: String? = nil, status: Int? = nil) {
        let failure =
            status.map { SocketFailure.handshake(status: $0, headers: [:]) } ?? SocketFailure.closed(code: code, reason: reason)
        let waiter = state.withLock { s -> CheckedContinuation<String, any Error>? in
            if s.closedWith == nil { s.closedWith = code }
            defer { s.waiter = nil }
            if s.waiter == nil { s.inbound.append(.failure(failure)) }
            return s.waiter
        }
        waiter?.resume(throwing: failure)
    }

    private func push(_ item: Result<String, any Error>) {
        let waiter = state.withLock { s -> CheckedContinuation<String, any Error>? in
            guard s.closedWith == nil else { return nil }
            if let w = s.waiter {
                s.waiter = nil
                return w
            }
            s.inbound.append(item)
            return nil
        }
        waiter?.resume(with: item)
    }
}

/// A wire that opens `GeminiFakeSocket`s: the next one from `script`, or a
/// default socket; `refuse` makes an open fail instead.
final class GeminiFakeSocketWire: NetworkWire {
    private struct State {
        var requests: [ClearedRequest] = []
        var sockets: [GeminiFakeSocket] = []
        var script: [Result<GeminiFakeSocket, any Error>] = []
    }

    private let state = Mutex(State())

    init(_ script: [Result<GeminiFakeSocket, any Error>] = []) {
        state.withLock { $0.script = script }
    }

    var requests: [ClearedRequest] { state.withLock { $0.requests } }
    var sockets: [GeminiFakeSocket] { state.withLock { $0.sockets } }

    /// Queues what the next opens give.
    func then(_ next: Result<GeminiFakeSocket, any Error>) {
        state.withLock { $0.script.append(next) }
    }

    func open(_ request: ClearedRequest) async throws -> WireResponse {
        throw SocketFailure.unsupported
    }

    func openSocket(_ request: ClearedRequest) async throws -> any SocketConnection {
        let next = state.withLock { s -> Result<GeminiFakeSocket, any Error> in
            s.requests.append(request)
            return s.script.isEmpty ? .success(GeminiFakeSocket()) : s.script.removeFirst()
        }
        let socket = try next.get()
        state.withLock { $0.sockets.append(socket) }
        return socket
    }

    /// The socket opened `index`-th (from 0), once it exists.
    func socket(_ index: Int) async -> GeminiFakeSocket? {
        guard await realTimeUntil({ sockets.count > index }) else { return nil }
        return sockets[index]
    }
}

/// True when `events` show a reconnect that kept the conversation
/// (`resumed`), or one that had to start a new conversation: a
/// `session_restarted` warning just before `.resumed`.
func geminiReconnected(_ events: [LiveEvent], resumed: Bool) -> Bool {
    for (i, event) in events.enumerated() where event == .resumed {
        let restarted = i > 0 && events[i - 1] == .warning(code: "session_restarted")
        if restarted != resumed { return true }
    }
    return false
}

/// Collects a backend's events as they come.
final class GeminiEventLog: Sendable {
    private final class Box: Sendable {
        let state = Mutex<(events: [LiveEvent], error: (any Error)?, ended: Bool)>(([], nil, false))
    }

    private let box = Box()
    private let task: Task<Void, Never>

    init(_ stream: AsyncThrowingStream<LiveEvent, any Error>) {
        let box = box
        task = Task {
            do {
                for try await event in stream { box.state.withLock { $0.events.append(event) } }
                box.state.withLock { $0.ended = true }
            } catch {
                box.state.withLock {
                    $0.error = error
                    $0.ended = true
                }
            }
        }
    }

    var events: [LiveEvent] { box.state.withLock { $0.events } }
    var error: (any Error)? { box.state.withLock { $0.error } }
    var ended: Bool { box.state.withLock { $0.ended } }

    var toolCalls: [ToolCall] {
        events.compactMap { if case .toolCall(let c) = $0 { c } else { nil } }
    }

    /// Waits (polling, no fixed sleep) until `condition` holds for the events.
    func until(_ condition: @escaping ([LiveEvent]) -> Bool) async -> Bool {
        await realTimeUntil { condition(self.events) }
    }

    func untilEnded() async -> Bool { await realTimeUntil { self.ended } }
}

/// The bundled Gemini entry, a transport that agreed to its realtime
/// address with a test key, and a backend on `wire`.
struct GeminiLiveRig {
    let wire: GeminiFakeSocketWire
    let consents: ConsentStore
    let clock: ManualClock
    let backend: GeminiLiveBackend
    let log: GeminiEventLog

    init(
        wire: GeminiFakeSocketWire = GeminiFakeSocketWire(), agreed: Bool = true, key: String? = geminiTestKey,
        options: GeminiLiveOptions = GeminiLiveOptions(), logSink: MemoryLogSink? = nil
    ) throws {
        self.wire = wire
        consents = settingsConsents()
        clock = ManualClock()
        let credentials = FakeCredentials(key.map { ["gemini": $0] } ?? [:])
        let transport = ProviderTransport(
            consents: consents, credentials: credentials, wire: wire, log: logSink.map { AppLog(sink: $0) })
        backend = try GeminiLiveBackend(
            vendor: vendor("gemini"), transport: transport, options: options, clock: clock,
            log: logSink.map { AppLog(sink: $0) })
        if agreed { consents.grant(backend.consentScope) }
        log = GeminiEventLog(backend.events)
    }

    static let tools = [
        ToolSpec(
            name: "act", description: "Run command lines in order.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object(["lines": .object(["type": .string("array"), "items": .object(["type": .string("string")])])]),
                "required": .array([.string("lines")]),
            ])),
        ToolSpec(
            name: "find", description: "Locate a visible element.",
            parameters: .object([
                "type": .string("object"), "properties": .object(["target": .object(["type": .string("string")])]),
            ])),
    ]

    func connect() async throws {
        try await backend.connect(instructions: "You operate the Mac for the user.", tools: Self.tools)
    }
}

/// A sample file's lines.
func geminiLiveSample(_ name: String) throws -> [String] {
    String(decoding: try Fixtures.data("gemini-live/\(name).jsonl", in: Bundle.module), as: UTF8.self)
        .split(separator: "\n").map(String.init).filter { !$0.isEmpty }
}

/// A server `toolCall` message with one call.
func geminiToolCall(id: String?, name: String, args: String) -> String {
    let idPart = id.map { "\"id\":\"\($0)\"," } ?? ""
    return "{\"toolCall\":{\"functionCalls\":[{\(idPart)\"name\":\"\(name)\",\"args\":\(args)}]}}"
}

func geminiFrame(seq: UInt32 = 1) -> Frame {
    Frame(
        seq: seq, jpeg: Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]), width: 4, height: 4, capturedAt: 0,
        mapping: Mapping(shotW: 4, shotH: 4, display: DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 4, heightPt: 4, scale: 1)),
        changed: nil, windowCount: nil, frontApp: nil)
}
