import AppCore
import Foundation
import Testing
import TestSupport

@testable import Providers

/// The Anthropic model list: the models endpoint first, every page; the
/// built-in names only when it cannot be read. No network: a scripted wire.
@Suite struct AnthropicModelsTests {
    func page(_ n: Int) throws -> String {
        String(decoding: try Fixtures.data("anthropic/models-page\(n).json", in: Bundle.module), as: UTF8.self)
    }

    @Test func readsEveryPageOfTheModelsEndpointWithoutUserContent() async throws {
        let v = vendor("anthropic")
        let wire = ScriptedWire([.json(200, try page(1)), .json(200, try page(2))])
        let models = try await AnthropicModels.list(transport: agreedTransport(v, wire: wire), vendor: v)
        #expect(models.map(\.id) == [
            "claude-fable-5-2", "claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-4-5-20251001", "claude-text-only-test",
        ])
        #expect(wire.requests.count == 2)
        let first = wire.requests[0].urlRequest
        #expect(first.httpMethod == "GET")
        #expect(first.url?.absoluteString == "https://api.anthropic.com/v1/models?limit=1000")
        #expect(first.httpBody == nil)
        #expect(first.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
        #expect(first.value(forHTTPHeaderField: "x-api-key") == "sk-test-planner-0000000000000000")
        #expect(wire.requests[1].urlRequest.url?.absoluteString
            == "https://api.anthropic.com/v1/models?limit=1000&after_id=claude-opus-5-5")

        #expect(models[0].displayName == "Claude Fable 5.2")
        #expect(models[0].seesImages == true)
        #expect(models[0].effortLevels == ["low", "medium", "high", "xhigh", "max"])
        #expect(models[3].effortLevels == [])
        #expect(!models[3].supportsLowEffort)
        #expect(models[4].seesImages == false)
        #expect(models[4].effortLevels == nil)
        #expect(models[4].supportsLowEffort, "no effort entry: the vendor table decides")
    }

    @Test func theListedCapabilitiesShapeTheModelAndItsRequests() async throws {
        let v = vendor("anthropic")
        let wire = ScriptedWire([.json(200, try page(1)), .json(200, try page(2))])
        let models = try await AnthropicModels.list(transport: agreedTransport(v, wire: wire), vendor: v)
        let textOnly = models[4].info(vendor: v)
        #expect(!textOnly.seesImages)
        #expect(textOnly.displayName == "Text Only Test")
        #expect(textOnly.vendor == "anthropic")
        #expect(textOnly.coordinates == .pixels)
        // Haiku 4.5 says it takes no effort: none is sent even if the table had one.
        let haiku = AnthropicOptions.apiKey(vendor: v, model: "claude-haiku-4-5", listed: models[3])
        #expect(haiku.extraFields["output_config"] == nil)
    }

    @Test func aListThatCannotBeReadFallsBackToTheBuiltInNames() async throws {
        let v = vendor("anthropic")
        let wire = ScriptedWire([.json(401, #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#)])
        let listing = await AnthropicModels.listOrBuiltIn(transport: agreedTransport(v, wire: wire), vendor: v)
        #expect(!listing.fromEndpoint)
        #expect((listing.failure as? ProviderError)?.kind == .unauthorized)
        #expect(listing.models.map(\.id) == ["claude-fable-5-2", "claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5"])
        #expect(listing.models.map(\.displayName) == ["Claude Fable 5.2", "Claude Opus 5.5", "Claude Sonnet 5.5", "Claude Haiku 5.5"])
        #expect(listing.models.allSatisfy { $0.info(vendor: v).seesImages })
    }

    @Test func aListReadFromTheEndpointIsUsedAsIs() async throws {
        let v = vendor("anthropic")
        let wire = ScriptedWire([.json(200, try page(2))])
        let listing = await AnthropicModels.listOrBuiltIn(transport: agreedTransport(v, wire: wire), vendor: v)
        #expect(listing.fromEndpoint)
        #expect(listing.failure == nil)
        #expect(listing.models.count == 3)
    }

    @Test func withoutConsentNothingIsSentAndTheBuiltInNamesAreUsed() async {
        let v = vendor("anthropic")
        let wire = ScriptedWire([.json(200, "{}")])
        let transport = ProviderTransport(consents: settingsConsents(), credentials: FakeCredentials(["anthropic": "k"]), wire: wire)
        let listing = await AnthropicModels.listOrBuiltIn(transport: transport, vendor: v)
        #expect(listing.failure is TransportRefusal)
        #expect(listing.models.count == 4)
        #expect(wire.requests.isEmpty)
    }

    @Test(arguments: [
        ScriptedWire.Reply.json(200, "<html>not json</html>"),
        .json(200, #"{"object":"list"}"#),
        .json(200, #"{"data":[]}"#),
    ])
    func anAnswerThatIsNotAModelListFallsBack(_ reply: ScriptedWire.Reply) async {
        let v = vendor("anthropic")
        let wire = ScriptedWire([reply])
        let listing = await AnthropicModels.listOrBuiltIn(transport: agreedTransport(v, wire: wire), vendor: v)
        #expect(!listing.fromEndpoint)
        #expect((listing.failure as? ProviderError)?.kind == .badReply)
        #expect(listing.models.count == 4)
    }

    @Test func pagingStopsAtItsLimitAndOnARepeatedCursor() async throws {
        let v = vendor("anthropic")
        let looping = #"{"data":[{"id":"claude-a"}],"has_more":true,"last_id":"claude-a"}"#
        let wire = ScriptedWire(Array(repeating: .json(200, looping), count: 10))
        let models = try await AnthropicModels.list(transport: agreedTransport(v, wire: wire), vendor: v)
        #expect(models.map(\.id) == ["claude-a"])
        #expect(wire.requests.count == 2, "the second page repeats the cursor: stop")

        var n = 0
        var pages: [ScriptedWire.Reply] = []
        for _ in 0..<10 {
            n += 1
            pages.append(.json(200, #"{"data":[{"id":"claude-m\#(n)"}],"has_more":true,"last_id":"claude-m\#(n)"}"#))
        }
        let endless = ScriptedWire(pages)
        let many = try await AnthropicModels.list(transport: agreedTransport(v, wire: endless), vendor: v)
        #expect(endless.requests.count == AnthropicModels.pageLimit)
        #expect(many.count == AnthropicModels.pageLimit)
    }

    @Test func entriesWithUnusableIdsAreSkipped() {
        let page = AnthropicModels.parse(Data(#"{"data":[{"id":""},{"id":"a b"},{"id":5},{"id":"claude-ok","display_name":""}]}"#.utf8))
        #expect(page?.models.map(\.id) == ["claude-ok"])
        #expect(page?.models.first?.displayName == "Claude Ok")
    }

    @Test func aServerThatCopiesTheProtocolIsAskedWithTheLongStandingVersion() async throws {
        let v = try bundledCatalog.custom(address: "https://proxy.example.com/anthropic", protocol: .anthropicMessages)
        let wire = ScriptedWire([.json(200, try page(2))])
        _ = try await AnthropicModels.list(transport: agreedTransport(v, wire: wire), vendor: v)
        let request = try #require(wire.requests.first).urlRequest
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
        #expect(request.url?.absoluteString.hasPrefix("https://proxy.example.com/anthropic/models?limit=1000") == true)
    }

    @Test(arguments: [
        ("claude-opus-5-5", "Claude Opus 5.5"),
        ("claude-fable-5-2", "Claude Fable 5.2"),
        ("claude-haiku-4-5-20251001", "Claude Haiku 4.5 20251001"),
        ("claude-sonnet-5", "Claude Sonnet 5"),
    ])
    func builtInNamesAreReadableModelIds(_ id: String, _ name: String) {
        #expect(AnthropicModels.displayName(for: id) == name)
    }
}
