import AppCore
import Foundation
import Testing

@testable import Providers

/// The Gemini planner over the real network path (`URLSessionWire`, a real
/// socket) against a local HTTP server on 127.0.0.1: what reaches the
/// server, a stream cut across writes, an error answer, and cancelling.
@Suite(.serialized) struct GeminiLocalNetworkTests {
    struct Setup {
        let server: LocalHTTPServer
        let planner: GeminiPlanner
    }

    static func setUp(_ handler: @escaping @Sendable (LocalHTTPServer.Request) -> LocalHTTPServer.Reply) async throws -> Setup {
        let server = try LocalHTTPServer(handler: handler)
        let port = try await server.start()
        var v = vendor("gemini")
        v.id = "gemini-local-test"
        v.baseURL = try ServiceAddress("http://127.0.0.1:\(port)/v1beta")
        let transport = agreedTransport(v, wire: URLSessionWire(), key: geminiTestKey)
        var options = GeminiOptions.apiKey(vendor: v, model: geminiModel.model)
        options.retry = .never
        let planner = GeminiPlanner(info: geminiModel, vendor: v, transport: transport, options: options, sleep: { _ in })
        return Setup(server: server, planner: planner)
    }

    static let firstEvent = "data: {\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"click 1 1\\n\"}],\"role\":\"model\"},\"index\":0}]}\r\n\r\n"

    @Test func theRequestReachesTheServerWithTheKeyInAHeaderAndTheStreamCompletes() async throws {
        let event = "data: {\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"say 你好\\n\"}],\"role\":\"model\"},\"finishReason\":\"STOP\",\"index\":0}],\"usageMetadata\":{\"promptTokenCount\":3,\"candidatesTokenCount\":4}}\r\n\r\n"
        let bytes = Data(event.utf8)
        let cut = bytes.firstIndex(of: 0xE4)! + 1
        let s = try await Self.setUp { _ in
            LocalHTTPServer.Reply(
                status: 200, headers: ["Content-Type": "text/event-stream"],
                parts: [.bytes(Data(Self.firstEvent.utf8)), .bytes(bytes[..<cut]), .pause(0.05), .bytes(bytes[cut...])])
        }
        defer { s.server.stop() }
        let result = await Collected.of(s.planner.stream(planRequest()))
        #expect(result.error == nil)
        #expect(result.finished)
        #expect(result.text == "click 1 1\nsay 你好\n")
        #expect(result.usage == [TokenUsage(input: 3, output: 4)])
        let request = try #require(s.server.requests.first)
        #expect(request.method == "POST")
        #expect(request.path == "/v1beta/models/gemini-3.8-flash:streamGenerateContent?alt=sse")
        #expect(request.headers["x-goog-api-key"] == geminiTestKey)
        #expect(request.headers["authorization"] == nil)
        #expect(request.headers["cookie"] == nil)
        let body = try #require(try JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        #expect(body["contents"] != nil)
    }

    @Test func anErrorAnswerIsClassifiedFromItsBody() async throws {
        let s = try await Self.setUp { _ in
            LocalHTTPServer.Reply(
                status: 400, headers: ["Content-Type": "application/json"],
                parts: [.bytes(Data(#"{"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","status":"INVALID_ARGUMENT","details":[{"@type":"type.googleapis.com/google.rpc.ErrorInfo","reason":"API_KEY_INVALID"}]}}"#.utf8))])
        }
        defer { s.server.stop() }
        let result = await Collected.of(s.planner.stream(planRequest()))
        #expect(result.providerError?.kind == .unauthorized)
        #expect(result.providerError?.status == 400)
        #expect(s.server.requests.count == 1)
    }

    @Test func cancellingTheReadingTaskClosesTheConnectionAtOnce() async throws {
        let s = try await Self.setUp { _ in
            LocalHTTPServer.Reply(status: 200, headers: ["Content-Type": "text/event-stream"], parts: [.bytes(Data(Self.firstEvent.utf8)), .hold])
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
        #expect(result.error == nil || result.error is CancellationError)
        let after = try #require(closedAfter, "the server never saw the connection close")
        print("measured: Gemini connection closed \(after) after cancelling the reader")
        #expect(after < .milliseconds(500), "closed \(after) after cancelling")
    }
}
