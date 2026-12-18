import AppCore
import Foundation
import Synchronization
import Testing

@testable import Providers

/// The chat completions planner over the real network path (`URLSessionWire`,
/// a socket) against a local HTTP server on 127.0.0.1: a stream sent in
/// small pieces, the field-drop retry, and cancelling closing the connection.
@Suite(.serialized) struct ChatCompletionsLocalServerTests {
    static func localVendor(port: UInt16) -> VendorDescriptor {
        var v = vendor("ollama")
        v.id = "local-compatible-test"
        v.baseURL = try! ServiceAddress("http://127.0.0.1:\(port)/v1")
        return v
    }

    static func planner(port: UInt16, memory: any RefusedFieldMemory) -> ChatCompletionsPlanner {
        let v = localVendor(port: port)
        var options = ChatCompletionsOptions.forVendor(v, model: "local-vlm")
        options.retry = .never
        return ChatCompletionsPlanner(
            info: testModel, vendor: v, transport: agreedTransport(v, wire: URLSessionWire()), options: options,
            memory: memory, sleep: { _ in })
    }

    static let firstDelta = #"data: {"choices":[{"index":0,"delta":{"content":"click 1 1\n"}}]}"# + "\n\n"

    @Test func aStreamSentInSmallPiecesArrivesWhole() async throws {
        let text = String(decoding: try compatibleSample("completed.sse"), as: UTF8.self)
        let server = try LocalHTTPServer { _ in .sse(text, pieces: 40) }
        let port = try await server.start()
        defer { server.stop() }
        let result = await Collected.of(Self.planner(port: port, memory: StoredRefusedFields(backend: MemorySettingsBackend())).stream(planRequest()))
        #expect(result.error == nil)
        #expect(result.finished)
        #expect(result.text == "click 412 230\ntype \"你好，世界\"\nsay 已完成 ✅\ndone")
        let request = try #require(server.requests.first)
        #expect(request.path == "/v1/chat/completions")
        #expect(request.headers["cookie"] == nil)
    }

    @Test func aRefusedFieldIsDroppedOnTheWire() async throws {
        let text = String(decoding: try compatibleSample("completed.sse"), as: UTF8.self)
        let calls = Mutex(0)
        let server = try LocalHTTPServer { _ in
            let n = calls.withLock {
                $0 += 1
                return $0
            }
            if n == 1 {
                return LocalHTTPServer.Reply(
                    status: 400, headers: ["Content-Type": "application/json"],
                    parts: [.bytes(Data(#"{"error":{"message":"unknown field `think`","type":"invalid_request_error"}}"#.utf8))])
            }
            return .sse(text, pieces: 3)
        }
        let port = try await server.start()
        defer { server.stop() }
        let memory = StoredRefusedFields(backend: MemorySettingsBackend())
        let result = await Collected.of(Self.planner(port: port, memory: memory).stream(planRequest()))
        #expect(result.finished)
        #expect(server.requests.count == 2)
        let bodies = try server.requests.map { try #require(try JSONSerialization.jsonObject(with: $0.body) as? [String: Any]) }
        #expect(bodies[0]["think"] as? Bool == false)
        #expect(bodies[1]["think"] == nil)
        #expect(bodies[1]["reasoning_effort"] as? String == "none")
    }

    @Test func cancellingTheReaderClosesTheConnectionAtOnce() async throws {
        let server = try LocalHTTPServer { _ in
            LocalHTTPServer.Reply(status: 200, headers: ["Content-Type": "text/event-stream"], parts: [.bytes(Data(Self.firstDelta.utf8)), .hold])
        }
        let port = try await server.start()
        defer { server.stop() }
        let planner = Self.planner(port: port, memory: StoredRefusedFields(backend: MemorySettingsBackend()))
        let firstText = AsyncStream<Void>.makeStream()
        let reader = Task { () -> Collected in
            var out = Collected()
            do {
                for try await event in planner.stream(planRequest()) {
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
        let closedAfter = await server.waitForClose(0, since: cancelledAt)
        let result = await reader.value
        #expect(result.text == "click 1 1\n")
        #expect(!result.finished)
        #expect(result.error == nil || result.error is CancellationError)
        let after = try #require(closedAfter, "the server never saw the connection close")
        print("measured: chat completions connection closed \(after) after cancelling the reader")
        #expect(after < .milliseconds(500), "closed \(after) after cancelling")
    }

    @Test func leavingTheLoopEarlyClosesTheConnectionAtOnce() async throws {
        let server = try LocalHTTPServer { _ in
            LocalHTTPServer.Reply(status: 200, headers: ["Content-Type": "text/event-stream"], parts: [.bytes(Data(Self.firstDelta.utf8)), .hold])
        }
        let port = try await server.start()
        defer { server.stop() }
        let planner = Self.planner(port: port, memory: StoredRefusedFields(backend: MemorySettingsBackend()))
        var leftAt = ContinuousClock.now
        for try await event in planner.stream(planRequest()) {
            if case .text = event {
                leftAt = .now
                break
            }
        }
        let after = try #require(await server.waitForClose(0, since: leftAt))
        #expect(after < .milliseconds(500), "closed \(after) after leaving the loop")
    }
}
