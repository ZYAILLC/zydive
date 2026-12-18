import AppCore
import Foundation
import Testing

@testable import Providers

/// The transport's checks hold for WebSockets too: the address, the
/// consent for every kind of content, the key; and later messages are
/// checked again (consent, images on a socket not opened for screenshots).
@Suite struct GeminiSocketGateTests {
    func gate(_ categories: Set<ConsentCategory>, agreed: Set<ConsentCategory>? = nil) throws
        -> (ProviderTransport, GeminiFakeSocketWire, VendorDescriptor, ConsentStore)
    {
        let (socketVendor, _) = try GeminiLiveSetup.endpoint(for: vendor("gemini"))
        let consents = settingsConsents()
        consents.grant(ConsentScope(vendor: "gemini", address: socketVendor.baseURL!, categories: agreed ?? categories))
        let wire = GeminiFakeSocketWire()
        let transport = ProviderTransport(consents: consents, credentials: FakeCredentials(["gemini": geminiTestKey]), wire: wire)
        return (transport, wire, socketVendor, consents)
    }

    @Test func aSocketOutsideTheVendorsAddressIsRefused() async throws {
        let (transport, wire, v, _) = try gate([.voice])
        for path in ["/../v1beta/models", "//evil.example/ws", "/a b"] {
            await #expect(throws: TransportRefusal.pathNotAllowed) {
                _ = try await transport.openSocket(ProviderRequest(method: .get, path: path, carries: [.voice]), to: v)
            }
        }
        #expect(wire.requests.isEmpty)
    }

    @Test func aSocketCarryingMoreThanWasAgreedIsRefused() async throws {
        let (transport, wire, v, _) = try gate([.voice, .screenshots], agreed: [.voice])
        await #expect(throws: TransportRefusal.self) {
            _ = try await transport.openSocket(ProviderRequest(method: .get, path: "/x", carries: [.voice, .screenshots]), to: v)
        }
        #expect(wire.requests.isEmpty)
    }

    @Test func imagesNeedASocketOpenedForScreenshots() async throws {
        let (transport, wire, v, _) = try gate([.voice])
        let socket = try await transport.openSocket(ProviderRequest(method: .get, path: "/x", carries: [.voice]), to: v)
        let frame = GeminiLiveSetup.encode(GeminiLiveSetup.video(Data([0xFF, 0xD8, 0xFF, 0xE0])))
        await #expect(throws: TransportRefusal.undeclaredImage) { try await socket.send(frame) }
        try await socket.send(GeminiLiveSetup.encode(GeminiLiveSetup.text("hello")))
        let sent = try #require(await wire.socket(0)).sentText
        #expect(sent == ["{\"realtimeInput\":{\"text\":\"hello\"}}"])
    }

    @Test func aWireWithoutSocketsCannotOpenOne() async throws {
        let (socketVendor, _) = try GeminiLiveSetup.endpoint(for: vendor("gemini"))
        let consents = settingsConsents()
        consents.grant(ConsentScope(vendor: "gemini", address: socketVendor.baseURL!, categories: [.voice]))
        let transport = ProviderTransport(
            consents: consents, credentials: FakeCredentials(["gemini": geminiTestKey]), wire: RecordingWire())
        await #expect(throws: SocketFailure.unsupported) {
            _ = try await transport.openSocket(ProviderRequest(method: .get, path: "/x", carries: [.voice]), to: socketVendor)
        }
    }
}
