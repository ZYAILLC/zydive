import AppCore
import Foundation
import Synchronization
import Testing

@testable import Providers

/// The real network path (`URLSessionWire`, a real socket) against a local
/// HTTP server on 127.0.0.1: replies arrive as they are sent, cancelling
/// closes the connection at once, warming leaves a connection to reuse.
@Suite(.serialized) struct LocalNetworkTests {
    /// A vendor entry pointing at the local server.
    static func localVendor(port: UInt16) -> VendorDescriptor {
        var v = vendor("ollama")
        v.id = "local-test"
        v.wireProtocol = .responses
        v.baseURL = try! ServiceAddress("http://127.0.0.1:\(port)/v1")
        v.modelsEndpoint = "/models"
        return v
    }

    struct Setup {
        let server: LocalHTTPServer
        let vendor: VendorDescriptor
        let transport: ProviderTransport
        let planner: ResponsesPlanner
    }

    static func setUp(
        retry: RetryPolicy = .never, _ handler: @escaping @Sendable (LocalHTTPServer.Request) -> LocalHTTPServer.Reply
    ) async throws -> Setup {
        let server = try LocalHTTPServer(handler: handler)
        let port = try await server.start()
        let v = localVendor(port: port)
        let transport = agreedTransport(v, wire: URLSessionWire())
        var options = ResponsesOptions.apiKey(vendor: v, model: "local-model")
        options.retry = retry
        let planner = ResponsesPlanner(info: testModel, vendor: v, transport: transport, options: options, sleep: { _ in })
        return Setup(server: server, vendor: v, transport: transport, planner: planner)
    }

    static let firstDelta = "event: response.output_text.delta\ndata: {\"type\":\"response.output_text.delta\",\"delta\":\"click 1 1\\n\"}\n\n"

    @Test func aStreamArrivesWhileTheServerIsStillSending() async throws {
        // The JSON of one event is cut inside a Chinese character across two
        // writes with a pause between them.
        let event = "data: {\"type\":\"response.output_text.delta\",\"delta\":\"say 你好\\n\"}\n\n"
        let bytes = Data(event.utf8)
        let cut = bytes.firstIndex(of: 0xE4)! + 1
        let s = try await Self.setUp { _ in
            LocalHTTPServer.Reply(
                status: 200, headers: ["Content-Type": "text/event-stream"],
                parts: [
                    .bytes(Data(Self.firstDelta.utf8)), .bytes(bytes[..<cut]), .pause(0.05), .bytes(bytes[cut...]),
                    .bytes(Data("data: {\"type\":\"response.completed\",\"response\":{\"usage\":{\"input_tokens\":3,\"output_tokens\":4}}}\n\n".utf8)),
                ])
        }
        defer { s.server.stop() }
        let result = await Collected.of(s.planner.stream(planRequest()))
        #expect(result.error == nil)
        #expect(result.finished)
        #expect(result.text == "click 1 1\nsay 你好\n")
        #expect(result.usage == [TokenUsage(input: 3, output: 4)])
        let request = try #require(s.server.requests.first)
        #expect(request.method == "POST")
        #expect(request.path == "/v1/responses")
        #expect(request.headers["cookie"] == nil)
        let body = try #require(try JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        #expect(body["stream"] as? Bool == true)
        #expect(body["store"] as? Bool == false)
    }

    @Test func cancellingTheReadingTaskClosesTheConnectionAtOnce() async throws {
        let s = try await Self.setUp { _ in
            LocalHTTPServer.Reply(status: 200, headers: ["Content-Type": "text/event-stream"], parts: [.bytes(Data(Self.firstDelta.utf8)), .hold])
        }
        defer { s.server.stop() }
        let firstText = AsyncStream<Void>.makeStream()
        let reader = Task { () -> Collected in
            var out = Collected()
            do {
                for try await event in s.planner.stream(planRequest()) {
                    if case .text(let t) = event {
                        out.text += t
                        firstText.continuation.yield()
                    }
                    if case .finished = event { out.finished = true }
                }
            } catch {
                out.error = error
            }
            return out
        }
        var it = firstText.stream.makeAsyncIterator()
        _ = await it.next()
        let cancelledAt = ContinuousClock.now
        reader.cancel()
        let closedAfter = await s.server.waitForClose(0, since: cancelledAt)
        let result = await reader.value
        #expect(result.text == "click 1 1\n")
        #expect(!result.finished)
        // A cancelled reader's loop simply ends (or throws CancellationError); it never finishes.
        #expect(result.error == nil || result.error is CancellationError)
        let after = try #require(closedAfter, "the server never saw the connection close")
        print("measured: connection closed \(after) after cancelling the reader")
        #expect(after < .milliseconds(500), "closed \(after) after cancelling")
    }

    @Test func leavingTheLoopEarlyClosesTheConnectionAtOnce() async throws {
        let s = try await Self.setUp { _ in
            LocalHTTPServer.Reply(status: 200, headers: ["Content-Type": "text/event-stream"], parts: [.bytes(Data(Self.firstDelta.utf8)), .hold])
        }
        defer { s.server.stop() }
        var leftAt = ContinuousClock.now
        for try await event in s.planner.stream(planRequest()) {
            if case .text = event {
                leftAt = .now
                break
            }
        }
        let after = try #require(await s.server.waitForClose(0, since: leftAt))
        #expect(after < .milliseconds(500), "closed \(after) after leaving the loop")
    }

    @Test func cancellingBeforeTheServerAnswersClosesTheConnection() async throws {
        let s = try await Self.setUp { _ in LocalHTTPServer.Reply(status: 200, parts: [], sendsHead: false) }
        defer { s.server.stop() }
        let reader = Task { await Collected.of(s.planner.stream(planRequest())) }
        #expect(await s.server.waitForRequests(1))
        let cancelledAt = ContinuousClock.now
        reader.cancel()
        let result = await reader.value
        #expect(!result.finished)
        #expect(result.error == nil || result.error is CancellationError)
        let after = try #require(await s.server.waitForClose(0, since: cancelledAt))
        #expect(after < .milliseconds(500), "closed \(after) after cancelling")
    }

    @Test func aDroppedRequestIsRetriedOnceOnANewConnection() async throws {
        let calls = Mutex(0)
        let s = try await Self.setUp(retry: .standard) { _ in
            let n = calls.withLock {
                $0 += 1
                return $0
            }
            if n == 1 { return LocalHTTPServer.Reply(status: 200, parts: [.drop], sendsHead: true) }
            return .sse("data: {\"type\":\"response.output_text.delta\",\"delta\":\"done\"}\n\ndata: {\"type\":\"response.completed\"}\n\n")
        }
        defer { s.server.stop() }
        let result = await Collected.of(s.planner.stream(planRequest()))
        #expect(result.finished)
        #expect(result.text == "done")
        #expect(s.server.requests.map(\.connection) == [0, 1])
    }

    @Test func warmingOpensTheConnectionTheNextRequestReuses() async throws {
        let s = try await Self.setUp { request in
            if request.method == "GET" {
                return LocalHTTPServer.Reply(status: 200, headers: ["Content-Type": "application/json"], parts: [.bytes(Data(#"{"data":[]}"#.utf8))])
            }
            return .sse("data: {\"type\":\"response.output_text.delta\",\"delta\":\"done\"}\n\ndata: {\"type\":\"response.completed\"}\n\n", pieces: 3)
        }
        defer { s.server.stop() }
        #expect(await s.planner.prewarm() == .warmed)
        #expect(s.server.connections.count == 1)
        let warm = try #require(s.server.requests.first)
        #expect(warm.method == "GET")
        #expect(warm.path == "/v1/models")
        #expect(warm.body.isEmpty)

        let result = await Collected.of(s.planner.stream(planRequest()))
        #expect(result.finished)
        #expect(s.server.requests.count == 2)
        #expect(s.server.requests.map(\.connection) == [0, 0], "the request reused the warmed connection")
        #expect(s.server.connections.count == 1)
    }

    @Test func warmingWithoutConsentSendsNothing() async throws {
        let server = try LocalHTTPServer { _ in .sse("") }
        let port = try await server.start()
        defer { server.stop() }
        let v = Self.localVendor(port: port)
        let transport = ProviderTransport(consents: settingsConsents(), credentials: FakeCredentials(), wire: URLSessionWire())
        let warmer = ConnectionWarmer(transport: transport)
        #expect(await warmer.warm(v) == .failed)
        try await Task.sleep(for: .milliseconds(50))
        #expect(server.connections.isEmpty)
    }
}
