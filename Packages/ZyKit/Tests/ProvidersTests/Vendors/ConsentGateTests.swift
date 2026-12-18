import AppCore
import Foundation
import Synchronization
import Testing

@testable import Providers

/// The transport is the only way out, and without a matching consent
/// nothing reaches the network: not a task, not a key check, not a model list.
@Suite struct ConsentGateTests {
    static let builtInIDs = bundledCatalog.builtIn.map(\.id)

    func transport(_ consents: ConsentStore, _ wire: RecordingWire, keys: [String: String]? = nil) -> ProviderTransport {
        let all = keys ?? Dictionary(uniqueKeysWithValues: Self.builtInIDs.map { ($0, "test-key-\($0)-0123456789") })
        return ProviderTransport(consents: consents, credentials: FakeCredentials(all), wire: wire)
    }

    static let requests: [ProviderRequest] = [
        ProviderRequest(path: "/chat/completions", body: Data("{\"messages\":[]}".utf8), carries: ConsentCategory.task),
        ProviderRequest(method: .get, path: "/models", carries: []),
        ProviderRequest(path: "/responses", body: Data("{}".utf8), carries: [.requestText]),
    ]

    @Test(arguments: builtInIDs)
    func withoutConsentNoRequestReachesTheNetwork(id: String) async {
        let wire = RecordingWire()
        let gate = transport(settingsConsents(), wire)
        for request in Self.requests {
            await #expect(throws: TransportRefusal.self) { try await gate.send(request, to: vendor(id)) }
        }
        #expect(wire.requests.isEmpty)
    }

    @Test func aRefusalSaysWhatToAskFor() async throws {
        let gate = transport(settingsConsents(), RecordingWire())
        let request = Self.requests[0]
        let error = await #expect(throws: TransportRefusal.self) { try await gate.send(request, to: vendor("openai")) }
        #expect(error == .consentNeeded(vendor: "openai", ConsentNeed(reason: .never, missing: ConsentCategory.task)))
    }

    @Test func withConsentTheRequestGoesToTheBaseAddressWithTheKey() async throws {
        let consents = settingsConsents()
        let wire = RecordingWire()
        let gate = transport(consents, wire)
        for id in ["openai", "anthropic", "gemini", "deepseek", "ollama"] { agree(consents, vendor(id)) }

        _ = try await gate.send(ProviderRequest(path: "/responses", headers: ["Content-Type": "application/json"], carries: ConsentCategory.task), to: vendor("openai"))
        _ = try await gate.send(ProviderRequest(path: "/messages", headers: ["anthropic-version": "2023-06-01"], carries: ConsentCategory.task), to: vendor("anthropic"))
        _ = try await gate.send(ProviderRequest(path: "/models/gemini-3-flash:streamGenerateContent?alt=sse", carries: ConsentCategory.task), to: vendor("gemini"))
        _ = try await gate.send(ProviderRequest(path: "/chat/completions", carries: ConsentCategory.task), to: vendor("deepseek"))
        _ = try await gate.send(ProviderRequest(path: "/chat/completions", carries: ConsentCategory.task), to: vendor("ollama"))

        let sent = wire.requests.map(\.urlRequest)
        #expect(sent.map { $0.url!.absoluteString } == [
            "https://api.openai.com/v1/responses",
            "https://api.anthropic.com/v1/messages",
            "https://generativelanguage.googleapis.com/v1beta/models/gemini-3-flash:streamGenerateContent?alt=sse",
            "https://api.deepseek.com/chat/completions",
            "http://localhost:11434/v1/chat/completions",
        ])
        #expect(sent[0].value(forHTTPHeaderField: "Authorization") == "Bearer test-key-openai-0123456789")
        #expect(sent[0].value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(sent[1].value(forHTTPHeaderField: "x-api-key") == "test-key-anthropic-0123456789")
        #expect(sent[1].value(forHTTPHeaderField: "Authorization") == nil)
        #expect(sent[2].value(forHTTPHeaderField: "x-goog-api-key") == "test-key-gemini-0123456789")
        #expect(sent[2].url?.query?.contains("key=") == false, "the key never goes in the address")
        #expect(sent[3].value(forHTTPHeaderField: "Authorization") == "Bearer test-key-deepseek-0123456789")
        #expect(sent[4].value(forHTTPHeaderField: "Authorization") == nil, "a local server gets no key")
        #expect(sent.allSatisfy { !$0.httpShouldHandleCookies })
        #expect(sent.allSatisfy { $0.cachePolicy == .reloadIgnoringLocalAndRemoteCacheData })
    }

    @Test func aConsentForOneVendorOrAddressDoesNotOpenAnother() async throws {
        let consents = settingsConsents()
        let wire = RecordingWire()
        let gate = transport(consents, wire)
        agree(consents, vendor("qwen-cn"))
        let request = Self.requests[0]
        await #expect(throws: TransportRefusal.self) { try await gate.send(request, to: vendor("qwen-intl")) }
        // Same vendor id, other address: a different service.
        var moved = vendor("qwen-cn")
        moved.baseURL = try ServiceAddress("https://dashscope.aliyuncs.com/compatible-mode/v2")
        await #expect(throws: TransportRefusal.self) { try await gate.send(request, to: moved) }
        #expect(wire.requests.isEmpty)
        _ = try await gate.send(request, to: vendor("qwen-cn"))
        #expect(wire.requests.count == 1)
    }

    @Test func aChangedCustomAddressIsANewVendorThatNeedsItsOwnConsent() async throws {
        let consents = settingsConsents()
        let wire = RecordingWire()
        let gate = transport(consents, wire, keys: [:])
        let first = try bundledCatalog.custom(address: "https://llm.example.com/v1", protocol: .chatCompletions)
        let second = try bundledCatalog.custom(address: "https://llm.example.com/v2", protocol: .chatCompletions)
        #expect(first.id != second.id)
        agree(consents, first)
        _ = try await gate.send(Self.requests[0], to: first)
        await #expect(throws: TransportRefusal.self) { try await gate.send(Self.requests[0], to: second) }
        #expect(wire.requests.count == 1)
    }

    @Test func requestsCarryingMoreThanWasAgreedAreRefused() async throws {
        let consents = settingsConsents()
        let wire = RecordingWire()
        let gate = transport(consents, wire)
        agree(consents, vendor("openai"), [.requestText])
        _ = try await gate.send(ProviderRequest(path: "/responses", carries: [.requestText]), to: vendor("openai"))
        let error = await #expect(throws: TransportRefusal.self) {
            try await gate.send(ProviderRequest(path: "/responses", carries: [.requestText, .screenshots]), to: vendor("openai"))
        }
        #expect(error == .consentNeeded(vendor: "openai", ConsentNeed(reason: .newCategories, missing: [.screenshots])))
        #expect(wire.requests.count == 1)
    }

    @Test func aConsentUnderAnOlderNoticeNoLongerCounts() async throws {
        let settings = SettingsStore(backend: MemorySettingsBackend())
        let wire = RecordingWire()
        agree(ConsentStore(settings: settings, noticeVersion: 1), vendor("mistral"))
        let gate = transport(ConsentStore(settings: settings, noticeVersion: 2), wire)
        let error = await #expect(throws: TransportRefusal.self) { try await gate.send(Self.requests[0], to: vendor("mistral")) }
        #expect(error == .consentNeeded(vendor: "mistral", ConsentNeed(reason: .outdatedNotice, missing: ConsentCategory.task)))
        #expect(wire.requests.isEmpty)
    }

    @Test func withdrawingConsentStopsTheNextRequest() async throws {
        let consents = settingsConsents()
        let wire = RecordingWire()
        let gate = transport(consents, wire)
        agree(consents, vendor("xai"))
        _ = try await gate.send(Self.requests[2], to: vendor("xai"))
        consents.revoke(vendor: "xai")
        await #expect(throws: TransportRefusal.self) { try await gate.send(Self.requests[2], to: vendor("xai")) }
        #expect(wire.requests.count == 1)
    }

    @Test func consentWithdrawnWhileTheKeyIsReadStopsTheRequest() async throws {
        let consents = settingsConsents()
        let wire = RecordingWire()
        agree(consents, vendor("openai"))
        let credentials = FakeCredentials(["openai": "test-key-openai-0123456789"]) { consents.revoke(vendor: "openai") }
        let gate = ProviderTransport(consents: consents, credentials: credentials, wire: wire)
        await #expect(throws: TransportRefusal.self) { try await gate.send(Self.requests[0], to: vendor("openai")) }
        #expect(credentials.readCount == 1)
        #expect(wire.requests.isEmpty)
    }

    @Test func refusedRequestsNeverReadTheKey() async {
        let credentials = FakeCredentials(["openai": "test-key-openai-0123456789"])
        let gate = ProviderTransport(consents: settingsConsents(), credentials: credentials, wire: RecordingWire())
        await #expect(throws: TransportRefusal.self) { try await gate.send(Self.requests[0], to: vendor("openai")) }
        #expect(credentials.readCount == 0)
    }

    @Test(arguments: [
        "/../admin", "/%2e%2e/admin", "//evil.example/v1/chat", "chat/completions", "/chat#x", "/chat completions",
        "/x%2f..%2fadmin", "/a\\b", "",
    ])
    func pathsOutsideTheBaseAddressAreRefused(path: String) async {
        let consents = settingsConsents()
        let wire = RecordingWire()
        agree(consents, vendor("openai"))
        let gate = transport(consents, wire)
        let error = await #expect(throws: TransportRefusal.self) {
            try await gate.send(ProviderRequest(path: path, carries: []), to: vendor("openai"))
        }
        #expect(error == .pathNotAllowed)
        #expect(wire.requests.isEmpty)
    }

    @Test(arguments: ["Authorization", "authorization", "X-Api-Key", "x-goog-api-key", "Cookie", "Proxy-Authorization", "Host", "api-key"])
    func adaptersCannotSetAuthOrCookieHeaders(name: String) async {
        let consents = settingsConsents()
        let wire = RecordingWire()
        agree(consents, vendor("openai"))
        let gate = transport(consents, wire)
        await #expect(throws: TransportRefusal.headerNotAllowed(name.lowercased())) {
            try await gate.send(ProviderRequest(path: "/responses", headers: [name: "x"], carries: []), to: vendor("openai"))
        }
        await #expect(throws: TransportRefusal.headerNotAllowed("invalid")) {
            try await gate.send(ProviderRequest(path: "/responses", headers: ["X-Note": "a\r\nAuthorization: Bearer y"], carries: []), to: vendor("openai"))
        }
        #expect(wire.requests.isEmpty)
    }

    @Test(arguments: [
        "{\"url\":\"data:image/jpeg;base64,AAAA\"}",
        "{\"url\":\"data:image\\/png;base64,AAAA\"}",
        "{\"inline_data\":{\"data\":\"/9j/4AAQSkZJRg\"}}",
        "{\"source\":{\"data\":\"iVBORw0KGgoAAAANS\"}}",
        "{\"b\":\"\\/9j\\/4AAQ\"}",
    ])
    func anImageInARequestThatDeclaresNoScreenshotsIsRefused(body: String) async throws {
        let consents = settingsConsents()
        let wire = RecordingWire()
        agree(consents, vendor("gemini"), [.requestText])
        let gate = transport(consents, wire)
        await #expect(throws: TransportRefusal.undeclaredImage) {
            try await gate.send(ProviderRequest(path: "/models/x:generateContent", body: Data(body.utf8), carries: [.requestText]), to: vendor("gemini"))
        }
        #expect(wire.requests.isEmpty)
        // Declared and agreed, the same body goes.
        agree(consents, vendor("gemini"), [.requestText, .screenshots])
        _ = try await gate.send(ProviderRequest(path: "/models/x:generateContent", body: Data(body.utf8), carries: [.requestText, .screenshots]), to: vendor("gemini"))
        #expect(wire.requests.count == 1)
    }

    @Test func plainTextMentioningImagesIsNotMistakenForOne() async throws {
        let consents = settingsConsents()
        agree(consents, vendor("openai"), [.requestText])
        let wire = RecordingWire()
        let body = Data("{\"input\":\"open the image folder /9j and data:text\"}".utf8)
        _ = try await transport(consents, wire).send(ProviderRequest(path: "/responses", body: body, carries: [.requestText]), to: vendor("openai"))
        #expect(wire.requests.count == 1)
    }

    @Test func aVendorThatNeedsAKeyIsNotCalledWithoutOne() async {
        let consents = settingsConsents()
        agree(consents, vendor("openai"))
        let wire = RecordingWire()
        await #expect(throws: TransportRefusal.missingKey) {
            try await transport(consents, wire, keys: [:]).send(Self.requests[1], to: vendor("openai"))
        }
        #expect(wire.requests.isEmpty)
    }

    @Test func theCustomTemplateHasNowhereToSend() async {
        let wire = RecordingWire()
        await #expect(throws: TransportRefusal.noAddress) {
            try await transport(settingsConsents(), wire).send(Self.requests[1], to: vendor("custom"))
        }
        #expect(wire.requests.isEmpty)
    }

    @Test func refusalsAndSendsAreLoggedByCodeOnly() async throws {
        let consents = settingsConsents()
        let sink = MemoryLogSink()
        let wire = RecordingWire(status: 201)
        let gate = ProviderTransport(
            consents: consents, credentials: FakeCredentials(["openai": "test-key-openai-0123456789"]), wire: wire,
            log: AppLog(sink: sink))
        await #expect(throws: TransportRefusal.self) { try await gate.send(Self.requests[0], to: vendor("openai")) }
        agree(consents, vendor("openai"))
        _ = try await gate.send(Self.requests[0], to: vendor("openai"))
        let entries = sink.all
        #expect(entries.map(\.kind) == ["provider_request", "provider_request"])
        #expect(entries[0].fields["outcome"] == .code("refused"))
        #expect(entries[0].fields["reason"] == .code("consent_needed"))
        #expect(entries[1].fields["outcome"] == .code("sent"))
        #expect(entries[1].fields["status"] == .int(201))
        #expect(!sink.lines.contains("api.openai.com"), "addresses are not logged")
    }
}
