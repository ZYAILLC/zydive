import AppCore
import Foundation
import Testing

@testable import Providers

/// An error that quotes the request, key and all, as a careless network
/// layer might.
struct EchoingError: Error, CustomStringConvertible {
    let request: ClearedRequest
    var description: String {
        "failed \(request.urlRequest.url!.absoluteString) with \(request.urlRequest.allHTTPHeaderFields ?? [:])"
    }
}

/// A wire that fails with an error carrying the headers it was given.
final class EchoingWire: NetworkWire {
    func open(_ request: ClearedRequest) async throws -> WireResponse { throw EchoingError(request: request) }
}

/// The key goes into the auth header and nowhere else: not the local log,
/// not error descriptions, not the request's own description.
@Suite struct KeyLogLeakTests {
    static let key = "sk-zydive-leaktest-9f8Q2xLmT4vB7nW1cK5eR3tY"
    static let tail = "R3tY"

    @Test func aKeyNeverReachesTheLogFiles() async throws {
        let folder = ScratchFolder()
        defer { folder.cleanUp() }
        let fileLog = FileLog(directory: folder.url.appending(path: "Logs"))
        let log = AppLog(sink: fileLog)
        let consents = settingsConsents()
        let keychain = KeychainStore(service: "svc.leak", calls: FakeKeychain())
        try keychain.save(try Secret(Self.key), for: "openai")
        try keychain.save(try Secret(Self.key), for: "gemini")
        try keychain.save(try Secret(Self.key), for: "anthropic")
        let body = Data("{\"input\":\"\(Self.key)\"}".utf8)

        // Refused (no consent), sent, and failed with an error quoting the key.
        let ok = ProviderTransport(consents: consents, credentials: keychain, wire: RecordingWire(status: 401, body: [Data("bad key \(Self.key)".utf8)]), log: log)
        let failing = ProviderTransport(consents: consents, credentials: keychain, wire: EchoingWire(), log: log)
        for id in ["openai", "gemini", "anthropic"] {
            let request = ProviderRequest(path: "/x", body: body, carries: [.requestText])
            await #expect(throws: TransportRefusal.self) { try await ok.send(request, to: vendor(id)) }
            agree(consents, vendor(id))
            let response = try await ok.send(request, to: vendor(id))
            for try await _ in response.body {}
            let error = await #expect(throws: EchoingError.self) { try await failing.send(request, to: vendor(id)) }
            #expect("\(error!)".contains(Self.key), "the error really carried the key past the transport")
        }
        // A keychain that fails.
        let broken = FakeKeychain()
        broken.failWith = -25293
        let lockedOut = ProviderTransport(consents: consents, credentials: KeychainStore(service: "svc.leak", calls: broken), wire: RecordingWire(), log: log)
        await #expect(throws: KeychainError.self) { try await lockedOut.send(ProviderRequest(path: "/x", carries: []), to: vendor("openai")) }

        let files = await fileLog.files()
        #expect(!files.isEmpty)
        let text = try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined()
        #expect(text.contains("provider_request"), "the requests were logged")
        #expect(!text.contains(Self.key))
        #expect(!text.contains("leaktest"))
        #expect(!text.contains(Self.tail))
        #expect(!text.contains("Bearer"))
    }

    @Test func descriptionsOfRequestsAndRefusalsHoldNoKey() async throws {
        let consents = settingsConsents()
        agree(consents, vendor("openai"))
        let wire = RecordingWire()
        let gate = ProviderTransport(consents: consents, credentials: FakeCredentials(["openai": Self.key]), wire: wire)
        let request = ProviderRequest(path: "/responses", body: Data("hello".utf8), carries: [.requestText])
        _ = try await gate.send(request, to: vendor("openai"))
        let cleared = try #require(wire.requests.first)
        #expect(cleared.urlRequest.value(forHTTPHeaderField: "Authorization") == "Bearer \(Self.key)")
        var dumped = ""
        dump(request, to: &dumped)
        for text in [dumped, "\(cleared)", String(describing: cleared), "\(request)", "\(TransportRefusal.missingKey)", "\(KeychainError.status(-1))"] {
            #expect(!text.contains(Self.key), "\(text)")
            #expect(!text.contains(Self.tail), "\(text)")
        }
    }
}
