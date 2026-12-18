import AppCore
import Foundation
import Synchronization
import Testing

@testable import Providers

/// Answers every request in a session with a scripted reply and records
/// the requests it saw. No real network is used.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    struct Reply: Sendable {
        var status: Int
        var headers: [String: String]
        var pieces: [Data]
    }

    static let reply = Mutex(Reply(status: 200, headers: [:], pieces: []))
    static let seen = Mutex<[URLRequest]>([])

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host?.hasSuffix(".invalid") == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.seen.withLock { $0.append(request) }
        let reply = Self.reply.withLock { $0 }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for piece in reply.pieces { client?.urlProtocol(self, didLoad: piece) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// The real wire, over a stubbed URL protocol: what it sends, how the body
/// arrives, and that it keeps no cookies, caches or redirects.
@Suite(.serialized) struct URLSessionWireTests {
    let stubVendor: VendorDescriptor = {
        var v = vendor("openai")
        v.id = "stubbed"
        v.baseURL = try! ServiceAddress("https://api.stub.invalid/v1")
        return v
    }()

    func gate(_ wire: URLSessionWire) -> ProviderTransport {
        let consents = settingsConsents()
        consents.grant(ConsentScope(vendor: stubVendor.id, address: stubVendor.baseURL!, categories: ConsentCategory.task))
        return ProviderTransport(consents: consents, credentials: FakeCredentials(["stubbed": "test-key-stubbed-0123456789"]), wire: wire)
    }

    @Test func aClearedRequestGoesOutAndTheBodyArrivesInPieces() async throws {
        StubProtocol.seen.withLock { $0 = [] }
        StubProtocol.reply.withLock {
            $0 = .init(status: 200, headers: ["Content-Type": "text/event-stream", "Set-Cookie": "a=b"], pieces: [Data("data: 1\n\n".utf8), Data("data: 2\n\n".utf8)])
        }
        let wire = URLSessionWire(protocolClasses: [StubProtocol.self])
        let response = try await gate(wire).send(
            ProviderRequest(path: "/responses", headers: ["Content-Type": "application/json"], body: Data("{}".utf8), carries: ConsentCategory.task),
            to: stubVendor)
        #expect(response.status == 200)
        #expect(response.headers["content-type"] == "text/event-stream")
        var received = Data()
        for try await piece in response.body { received.append(piece) }
        #expect(String(decoding: received, as: UTF8.self) == "data: 1\n\ndata: 2\n\n")
        let seen = try #require(StubProtocol.seen.withLock { $0.first })
        #expect(seen.url?.absoluteString == "https://api.stub.invalid/v1/responses")
        #expect(seen.httpMethod == "POST")
        #expect(seen.value(forHTTPHeaderField: "Authorization") == "Bearer test-key-stubbed-0123456789")
        #expect(seen.value(forHTTPHeaderField: "Cookie") == nil)
    }

    @Test func theSessionKeepsNoCookiesCachesOrCredentials() {
        let c = URLSessionWire().configuration
        #expect(c.urlCache == nil)
        #expect(c.httpCookieStorage == nil)
        #expect(c.httpShouldSetCookies == false)
        #expect(c.httpCookieAcceptPolicy == .never)
        #expect(c.urlCredentialStorage == nil)
        #expect(c.requestCachePolicy == .reloadIgnoringLocalAndRemoteCacheData)
    }

    @Test func redirectsAreNeverFollowed() async {
        let relay = WireRelay()
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: URL(string: "https://api.stub.invalid/v1/x")!)
        let response = HTTPURLResponse(url: task.originalRequest!.url!, statusCode: 307, httpVersion: nil, headerFields: ["Location": "https://evil.invalid/"])!
        let followed = await withCheckedContinuation { (c: CheckedContinuation<URLRequest?, Never>) in
            relay.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: URLRequest(url: URL(string: "https://evil.invalid/")!)) { c.resume(returning: $0) }
        }
        #expect(followed == nil)
    }

    @Test func nothingIsSentWithoutConsentEvenOnTheRealWire() async {
        StubProtocol.seen.withLock { $0 = [] }
        let wire = URLSessionWire(protocolClasses: [StubProtocol.self])
        let transport = ProviderTransport(consents: settingsConsents(), credentials: FakeCredentials(), wire: wire)
        await #expect(throws: TransportRefusal.self) {
            try await transport.send(ProviderRequest(path: "/responses", carries: []), to: stubVendor)
        }
        #expect(StubProtocol.seen.withLock { $0.isEmpty })
    }
}
