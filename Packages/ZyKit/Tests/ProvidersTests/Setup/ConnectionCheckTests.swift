import AppCore
import Foundation
import Testing

@testable import Providers

/// Checking a key or a local server: one model-list request through the
/// consent gate, the key held in memory only, failures in the words the
/// key form shows.
@Suite struct ConnectionCheckTests {
    let key = try! Secret("sk-test-check-000000000000")

    func check(_ wire: any NetworkWire, consents: ConsentStore = settingsConsents()) -> ConnectionCheck {
        ConnectionCheck(consents: consents, wire: wire)
    }

    @Test func nothingIsSentBeforeTheUserAgreedToContactTheVendor() async throws {
        let wire = ScriptedWire([.json(200, #"{"data":[{"id":"gpt-5.2"}]}"#)])
        let c = check(wire)
        await #expect(throws: ConnectFailure.other) { try await c.models(vendor: vendor("openai"), key: key) }
        #expect(wire.requests.isEmpty, "refused before the wire")

        c.agreeToContact(vendor("openai"))
        let records = c.consents.records
        #expect(records.count == 1)
        #expect(records.first?.categories == [], "contact only: no user content")
        #expect(try await c.models(vendor: vendor("openai"), key: key) == ["gpt-5.2"])
        let sent = try #require(wire.requests.first?.urlRequest)
        #expect(sent.url?.absoluteString == "https://api.openai.com/v1/models")
        #expect(sent.httpMethod == "GET")
        #expect(sent.httpBody == nil)
        #expect(sent.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test-check-000000000000")
        #expect(!ConsentStore(settings: c.consents.settings).check(
            ConsentScope(vendor: "openai", address: vendor("openai").baseURL!, categories: [.screenshots])).isGranted,
            "checking never agrees to task content")
    }

    @Test func agreeingTwiceKeepsOneRecord() {
        let c = check(ScriptedWire([]))
        c.agreeToContact(vendor("openai"))
        c.agreeToContact(vendor("openai"))
        #expect(c.consents.records.count == 1)
    }

    @Test func theKeyIsOnlyOfferedToItsOwnVendor() async throws {
        let one = OneKey(vendor: "openai", key: key)
        #expect(try await one.credential(for: "openai") != nil)
        #expect(try await one.credential(for: "anthropic") == nil)
    }

    @Test func listFormatsOfEveryProtocolAreRead() {
        #expect(ConnectionCheck.modelIDs(in: Data(#"{"data":[{"id":"a"},{"id":"b"},{"id":"a"},{"x":1}]}"#.utf8)) == ["a", "b"])
        #expect(
            ConnectionCheck.modelIDs(in: Data(#"{"models":[{"name":"models/gemini-3-flash"},{"name":"custom"}]}"#.utf8))
                == ["gemini-3-flash", "custom"])
        #expect(ConnectionCheck.modelIDs(in: Data("[]".utf8)).isEmpty)
        #expect(ConnectionCheck.modelIDs(in: Data("<html>".utf8)).isEmpty)
    }

    @Test(arguments: [
        (401, #"{"error":{"code":"invalid_api_key","message":"bad"}}"#, ConnectFailure.badKey),
        (429, #"{"error":{"code":"insufficient_quota","message":"none left"}}"#, .noCredit),
        (403, #"{"error":{"code":"unsupported_country_region_territory","message":"Country, region, or territory not supported"}}"#, .regionUnsupported),
        (500, #"{"error":{"message":"oops"}}"#, .network),
        (200, #"{"data":[]}"#, .noModels),
    ])
    func failuresAreNamed(status: Int, body: String, expected: ConnectFailure) async {
        let c = check(ScriptedWire([.json(status, body)]))
        c.agreeToContact(vendor("openai"))
        await #expect(throws: expected) { try await c.models(vendor: vendor("openai"), key: key) }
    }

    @Test func aLocalServerThatIsNotUpSaysSoAndOthersSayNetwork() async {
        let local = check(ScriptedWire([.fail(URLError(.cannotConnectToHost))]))
        local.agreeToContact(vendor("ollama"))
        await #expect(throws: ConnectFailure.notRunning) { try await local.models(vendor: vendor("ollama"), key: nil) }

        let remote = check(ScriptedWire([.fail(URLError(.cannotConnectToHost))]))
        remote.agreeToContact(vendor("openai"))
        await #expect(throws: ConnectFailure.network) { try await remote.models(vendor: vendor("openai"), key: key) }
    }

    @Test func aMissingKeyForAVendorThatNeedsOneIsABadKey() async {
        let c = check(ScriptedWire([.json(200, #"{"data":[{"id":"x"}]}"#)]))
        c.agreeToContact(vendor("openai"))
        await #expect(throws: ConnectFailure.badKey) { try await c.models(vendor: vendor("openai"), key: nil) }
    }

    @Test func localServersNeedNoKey() async throws {
        let wire = ScriptedWire([.json(200, #"{"object":"list","data":[{"id":"qwen3-vl:8b"}]}"#)])
        let c = check(wire)
        c.agreeToContact(vendor("ollama"))
        #expect(try await c.models(vendor: vendor("ollama"), key: nil) == ["qwen3-vl:8b"])
        #expect(wire.requests.first?.urlRequest.url?.absoluteString == "http://localhost:11434/v1/models")
        #expect(wire.requests.first?.urlRequest.value(forHTTPHeaderField: "Authorization") == nil)
    }
}
