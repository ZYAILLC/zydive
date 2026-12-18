import AppCore
import Foundation
import Synchronization
import Testing
import TestSupport

@testable import Providers

/// A scripted OpenAI Realtime server behind a fake wire: each opened
/// socket follows the next plan, records what the client sent, and answers
/// `session.update` with `session.updated` like the real server.
final class RealtimeServerWire: NetworkWire {
    enum Plan: Sendable {
        /// Accept the connection.
        case accept
        /// Refuse the handshake with this HTTP status.
        case refuse(Int)
        /// The network fails before a handshake.
        case fail(URLError)
        /// Accept, but answer `session.update` with this error event.
        case rejectSession(String)
        /// Accept, and never answer `session.update` (a stalled server).
        case stall
    }

    private let plans: Mutex<[Plan]>
    private let opened = Mutex<[ClearedRequest]>([])
    private let sockets = Mutex<[FakeRealtimeSocket]>([])

    init(_ plans: [Plan] = [.accept]) {
        self.plans = Mutex(plans)
    }

    var requests: [ClearedRequest] { opened.withLock { $0 } }
    var connections: [FakeRealtimeSocket] { sockets.withLock { $0 } }
    /// The newest connection.
    var socket: FakeRealtimeSocket? { connections.last }

    func open(_ request: ClearedRequest) async throws -> WireResponse {
        throw URLError(.unsupportedURL)
    }

    func openSocket(_ request: ClearedRequest) async throws -> any SocketConnection {
        opened.withLock { $0.append(request) }
        let plan = plans.withLock { $0.isEmpty ? Plan.fail(URLError(.cannotConnectToHost)) : $0.removeFirst() }
        switch plan {
        case .refuse(let status):
            throw SocketFailure.handshake(status: status, headers: ["x-request-id": "req_test"])
        case .fail(let error):
            throw error
        case .accept, .rejectSession, .stall:
            let socket = FakeRealtimeSocket(plan: plan)
            sockets.withLock { $0.append(socket) }
            return socket
        }
    }
}

/// One fake realtime connection.
final class FakeRealtimeSocket: SocketConnection {
    private struct State {
        var sent: [String] = []
        var inbox: [String] = []
        var waiter: CheckedContinuation<String, any Error>?
        var ending: (any Error)?
        var closedByClient = false
    }

    private let state = Mutex(State())
    private let plan: RealtimeServerWire.Plan

    init(plan: RealtimeServerWire.Plan) {
        self.plan = plan
        push(#"{"type":"session.created","event_id":"event_1","session":{"type":"realtime","id":"sess_1"}}"#)
    }

    /// Every message the client sent, as JSON text.
    var sent: [String] { state.withLock { $0.sent } }
    /// The sent messages as objects.
    var sentObjects: [[String: Any]] {
        sent.compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
    }
    /// The `type` of every sent message.
    var sentTypes: [String] { sentObjects.map { $0["type"] as? String ?? "" } }
    var closedByClient: Bool { state.withLock { $0.closedByClient } }

    func send(_ text: String) async throws {
        let ended = state.withLock { s -> (any Error)? in
            if let e = s.ending { return e }
            s.sent.append(text)
            return nil
        }
        if let ended { throw ended }
        if text.contains(#""type":"session.update""#) {
            switch plan {
            case .rejectSession(let code):
                push(#"{"type":"error","event_id":"event_2","error":{"type":"invalid_request_error","code":"\#(code)","message":"bad","param":"session.model"}}"#)
            case .stall:
                break
            default:
                push(#"{"type":"session.updated","event_id":"event_2","session":{"type":"realtime"}}"#)
            }
        }
    }

    func receive() async throws -> String {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, any Error>) in
            let ready: Result<String, any Error>? = state.withLock { s in
                if !s.inbox.isEmpty { return .success(s.inbox.removeFirst()) }
                if let e = s.ending { return .failure(e) }
                s.waiter = c
                return nil
            }
            if let ready { c.resume(with: ready) }
        }
    }

    func close() {
        end(CancellationError(), byClient: true)
    }

    /// The server sends `json`.
    func push(_ json: String) {
        let waiter = state.withLock { s -> CheckedContinuation<String, any Error>? in
            guard s.ending == nil else { return nil }
            if let w = s.waiter {
                s.waiter = nil
                return w
            }
            s.inbox.append(json)
            return nil
        }
        waiter?.resume(returning: json)
    }

    /// The connection drops (the server goes away).
    func drop(code: Int = 1006) {
        end(SocketFailure.closed(code: code), byClient: false)
    }

    private func end(_ error: any Error, byClient: Bool) {
        let waiter = state.withLock { s -> CheckedContinuation<String, any Error>? in
            guard s.ending == nil else { return nil }
            s.ending = error
            s.closedByClient = byClient
            s.inbox.removeAll()
            defer { s.waiter = nil }
            return s.waiter
        }
        waiter?.resume(throwing: error)
    }

    /// Waits until the client sent a message of `type` (`count` of them).
    func waitForSent(_ type: String, count: Int = 1) async -> Bool {
        await realTimeUntil { self.sentTypes.filter { $0 == type }.count >= count }
    }
}

/// A realtime backend over a scripted server, its consents and clock.
struct RealtimeRig {
    let wire: RealtimeServerWire
    let consents: ConsentStore
    let clock: ManualClock
    let backend: OpenAIRealtimeBackend
    let log: MemoryLogSink

    static let key = "sk-realtime-test-0000000000000000"

    init(
        _ plans: [RealtimeServerWire.Plan] = [.accept], agreed: Set<ConsentCategory>? = OpenAIRealtimeOptions.liveContent,
        options: (inout OpenAIRealtimeOptions) -> Void = { _ in }, key: String? = RealtimeRig.key
    ) {
        wire = RealtimeServerWire(plans)
        consents = settingsConsents()
        let v = vendor("openai")
        if let agreed { agree(consents, v, agreed) }
        clock = ManualClock()
        log = MemoryLogSink()
        let transport = ProviderTransport(
            consents: consents, credentials: FakeCredentials(key.map { ["openai": $0] } ?? [:]), wire: wire,
            log: AppLog(sink: log))
        var o = OpenAIRealtimeOptions(model: "gpt-realtime-2.1")
        options(&o)
        backend = OpenAIRealtimeBackend(vendor: v, transport: transport, options: o, clock: clock)
    }

    static let tools = [
        ToolSpec(
            name: "act", description: "Run command lines.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object(["lines": .object(["type": .string("array"), "items": .object(["type": .string("string")])])]),
                "required": .array([.string("lines")]),
            ]))
    ]

    /// Connects with the test tools.
    func connect() async throws {
        try await backend.connect(instructions: "You are a test assistant.", tools: Self.tools)
    }
}

/// Reads events one by one with a bound on how long to wait for each.
final class EventReader {
    private var iterator: AsyncThrowingStream<LiveEvent, any Error>.AsyncIterator
    private(set) var error: (any Error)?
    private(set) var finished = false

    init(_ stream: AsyncThrowingStream<LiveEvent, any Error>) {
        iterator = stream.makeAsyncIterator()
    }

    /// The next event; nil when the stream ended (`error` says how).
    func next() async -> LiveEvent? {
        do {
            let event = try await iterator.next()
            if event == nil { finished = true }
            return event
        } catch {
            self.error = error
            finished = true
            return nil
        }
    }

    /// Events until one matches `stop` (included), or the stream ends.
    func until(_ stop: (LiveEvent) -> Bool) async -> [LiveEvent] {
        var out: [LiveEvent] = []
        while let e = await next() {
            out.append(e)
            if stop(e) { break }
        }
        return out
    }
}

/// A completed function call as the server sends it.
func functionCallDone(callID: String, name: String = "act", arguments: String = #"{\"lines\":[\"click @\\\"Send\\\"\"]}"#)
    -> String
{
    #"{"type":"response.output_item.done","event_id":"event_9","response_id":"resp_1","output_index":0,"item":{"id":"item_\#(callID)","type":"function_call","status":"completed","name":"\#(name)","call_id":"\#(callID)","arguments":"\#(arguments)"}}"#
}
