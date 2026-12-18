import AppCore
import Foundation
import Testing
import TestSupport

@testable import Providers

/// WebSockets go through the same gate as every other request: consent for
/// the vendor, address and content first, the key added by the transport,
/// and every message checked again.
@Suite struct ProviderSocketGateTests {
    static let voice = ProviderRequest(method: .get, path: "/realtime?model=m", carries: [.voice, .requestText])

    @Test func aSocketWithoutConsentNeverReachesTheWire() async throws {
        let wire = RealtimeServerWire()
        let transport = ProviderTransport(consents: settingsConsents(), credentials: FakeCredentials(["openai": "sk-a"]), wire: wire)
        await #expect(throws: TransportRefusal.self) { try await transport.openSocket(Self.voice, to: vendor("openai")) }
        #expect(wire.requests.isEmpty)
    }

    @Test func onlyAGetBelowTheBaseAddressOpensAndItBecomesWss() async throws {
        let wire = RealtimeServerWire([.accept])
        let consents = settingsConsents()
        agree(consents, vendor("openai"), [.voice, .requestText])
        let transport = ProviderTransport(consents: consents, credentials: FakeCredentials(["openai": "sk-a"]), wire: wire)
        var post = Self.voice
        post.method = .post
        await #expect(throws: TransportRefusal.pathNotAllowed) { try await transport.openSocket(post, to: vendor("openai")) }
        var escape = Self.voice
        escape.path = "/../realtime"
        await #expect(throws: TransportRefusal.pathNotAllowed) { try await transport.openSocket(escape, to: vendor("openai")) }
        var header = Self.voice
        header.headers = ["Authorization": "Bearer other"]
        await #expect(throws: TransportRefusal.headerNotAllowed("authorization")) { try await transport.openSocket(header, to: vendor("openai")) }
        #expect(wire.requests.isEmpty)

        let socket = try await transport.openSocket(Self.voice, to: vendor("openai"))
        #expect(wire.requests.first?.urlRequest.url?.absoluteString == "wss://api.openai.com/v1/realtime?model=m")
        #expect(wire.requests.first?.urlRequest.value(forHTTPHeaderField: "Authorization") == "Bearer sk-a")
        #expect(socket.carries == [.voice, .requestText])
        socket.close()
    }

    @Test func everyMessageIsCheckedAgain() async throws {
        let wire = RealtimeServerWire([.accept])
        let consents = settingsConsents()
        agree(consents, vendor("openai"), [.voice, .requestText])
        let transport = ProviderTransport(consents: consents, credentials: FakeCredentials(["openai": "sk-a"]), wire: wire)
        let socket = try await transport.openSocket(Self.voice, to: vendor("openai"))
        let fake = try #require(wire.socket)

        // An image on a connection agreed without screenshots.
        await #expect(throws: TransportRefusal.undeclaredImage) {
            try await socket.send(#"{"image_url":"data:image/jpeg;base64,/9j/4AAQ"}"#)
        }
        try await socket.send(#"{"type":"input_audio_buffer.append","audio":"AAEC"}"#)
        #expect(fake.sentTypes == ["input_audio_buffer.append"])

        // Consent withdrawn mid-session: nothing more goes out, the socket closes.
        consents.revoke(vendor: "openai")
        await #expect(throws: TransportRefusal.self) { try await socket.send(#"{"type":"input_audio_buffer.append","audio":"AAEC"}"#) }
        #expect(fake.sentTypes == ["input_audio_buffer.append"])
        #expect(fake.closedByClient)
    }

    @Test func httpOnlyWiresRefuseSockets() async throws {
        let consents = settingsConsents()
        agree(consents, vendor("openai"), [.voice, .requestText])
        let transport = ProviderTransport(consents: consents, credentials: FakeCredentials(["openai": "sk-a"]), wire: RecordingWire())
        await #expect(throws: SocketFailure.unsupported) { try await transport.openSocket(Self.voice, to: vendor("openai")) }
    }
}

/// The realtime session over the real socket path (`URLSessionWire`, a
/// real WebSocket) against a local server on 127.0.0.1. No window, no
/// input, no vendor: only loopback traffic.
@Suite(.serialized) struct RealtimeLocalSocketTests {
    static func localVendor(port: UInt16) -> VendorDescriptor {
        var v = vendor("openai")
        v.id = "local-realtime"
        v.baseURL = try! ServiceAddress("http://127.0.0.1:\(port)/v1")
        return v
    }

    static func server() throws -> LocalWebSocketServer {
        try LocalWebSocketServer(greeting: [RealtimeSamples.sessionCreated]) { text in
            text.contains(#""type":"session.update""#) ? [#"{"type":"session.updated","session":{"type":"realtime"}}"#] : []
        }
    }

    @Test func aSessionRunsOverARealSocketAndResumesAfterTheServerDrops() async throws {
        let server = try Self.server()
        let port = try await server.start()
        defer { server.stop() }
        let v = Self.localVendor(port: port)
        let consents = settingsConsents()
        agree(consents, v, OpenAIRealtimeOptions.liveContent)
        let transport = ProviderTransport(consents: consents, credentials: FakeCredentials([v.id: "sk-local-0000"]), wire: URLSessionWire())
        let clock = ManualClock()
        let backend = OpenAIRealtimeBackend(vendor: v, transport: transport, options: OpenAIRealtimeOptions(model: "gpt-realtime-2.1"), clock: clock)
        let reader = EventReader(backend.events)

        try await backend.connect(instructions: "Test.", tools: RealtimeRig.tools)
        #expect(server.handshakeHeaders.first?["authorization"] == "Bearer sk-local-0000")
        try await backend.send(audio: Data([1, 0, 2, 0]))
        #expect(await realTimeUntil { server.received.contains { $0.contains("input_audio_buffer.append") } })

        server.push(functionCallDone(callID: "call_local"))
        guard case .toolCall(let call) = await reader.next() else {
            Issue.record("no tool call over the socket")
            return
        }
        #expect(call.id == "call_local")
        try await backend.reply(to: call, .object(["ok": .bool(true)]))
        #expect(await realTimeUntil { server.received.contains { $0.contains("function_call_output") } })

        server.dropAll()
        #expect(await reader.next() == .reconnecting(attempt: 1))
        #expect(await clock.waitForSleepers(1))
        clock.advance(by: 1)
        #expect(await reader.next() == .resumed)
        #expect(server.connectionCount == 2)
        server.push(functionCallDone(callID: "call_local"))
        server.push(RealtimeSamples.speechStopped)
        #expect(await reader.next() == .userSpeaking(false), "the call that ran is not handed out again")

        await backend.close()
        #expect(await reader.next() == nil)
        #expect(await realTimeUntil { server.closedCount >= 2 })
    }

    @Test func closingWhileTheServerIsSilentReturnsAtOnce() async throws {
        // A server that accepts but never answers the session update.
        let server = try LocalWebSocketServer(greeting: [RealtimeSamples.sessionCreated])
        let port = try await server.start()
        defer { server.stop() }
        let v = Self.localVendor(port: port)
        let consents = settingsConsents()
        agree(consents, v, OpenAIRealtimeOptions.liveContent)
        let transport = ProviderTransport(consents: consents, credentials: FakeCredentials([v.id: "sk-local-0000"]), wire: URLSessionWire())
        let backend = OpenAIRealtimeBackend(vendor: v, transport: transport, options: OpenAIRealtimeOptions(model: "gpt-realtime-2.1"), clock: ManualClock())
        let connecting = Task { try await backend.connect(instructions: "Test.", tools: []) }
        #expect(await realTimeUntil { server.received.contains { $0.contains("session.update") } })
        let start = ContinuousClock.now
        await backend.close()
        let result = await connecting.result
        #expect(throws: RealtimeSessionError.closed) { try result.get() }
        #expect(ContinuousClock.now - start < .seconds(2))
        #expect(await realTimeUntil { server.closedCount >= 1 })
    }
}
