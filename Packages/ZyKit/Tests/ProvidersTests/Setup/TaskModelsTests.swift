import AppCore
import Foundation
import Testing

@testable import Providers

/// The planner and judge a task gets from the user's model choice: the
/// right wire format per vendor, the consent check before anything is
/// sent, and the ChatGPT plan through its sign-in.
@Suite struct TaskModelsTests {
    static let key = "sk-test-taskmodels-0000000000"

    func models(
        _ wire: any NetworkWire, consents: ConsentStore, chatGPT: ChatGPTSession? = nil, fast: Bool = false
    ) -> TaskModels {
        TaskModels(
            catalog: bundledCatalog, consents: consents,
            credentials: FakeCredentials([
                "openai": Self.key, "anthropic": Self.key, "gemini": Self.key, "deepseek": Self.key, "xai": Self.key,
            ]),
            wire: wire, chatGPT: chatGPT, refusedFields: StoredRefusedFields(backend: MemorySettingsBackend()),
            fastReplies: { fast })
    }

    /// "Faster replies" asks OpenAI for its Fast mode; off, and for other
    /// vendors on the same wire format, the field is never sent.
    @Test(arguments: [("openai", true, "priority"), ("openai", false, nil), ("xai", true, nil)] as [(String, Bool, String?)])
    func fastRepliesAskOpenAIForItsFastMode(vendor id: String, fast: Bool, tier: String?) async throws {
        let consents = settingsConsents()
        agree(consents, vendor(id))
        let wire = ScriptedWire([.fail(URLError(.cannotConnectToHost)), .fail(URLError(.cannotConnectToHost))])
        let planner = try models(wire, consents: consents, fast: fast).planner(ModelChoice(vendor: id, model: "m-1"))
        _ = await firstAddress(planner, wire: wire)
        let body = try #require(wire.requests.first?.urlRequest.httpBody)
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(object["service_tier"] as? String == tier)
    }

    static let request = PlanRequest(
        instructions: "rules", context: "Task: say hello", frame: nil, table: nil, userLanguage: "en")

    /// Streams one request and returns the address it went to.
    func firstAddress(_ planner: any Planner, wire: ScriptedWire) async -> String? {
        do {
            for try await _ in planner.stream(Self.request) {}
        } catch {}
        return wire.requests.first?.urlRequest.url?.absoluteString
    }

    @Test(arguments: [
        ("openai", "gpt-5.2", "https://api.openai.com/v1/responses"),
        ("deepseek", "deepseek-chat", "https://api.deepseek.com/chat/completions"),
        ("anthropic", "claude-sonnet-5-5", "https://api.anthropic.com/v1/messages"),
        ("gemini", "gemini-3-flash", "streamGenerateContent"),
    ])
    func eachVendorPlansInItsOwnWireFormat(vendor id: String, model: String, address: String) async throws {
        let consents = settingsConsents()
        agree(consents, vendor(id))
        let wire = ScriptedWire([.fail(URLError(.cannotConnectToHost)), .fail(URLError(.cannotConnectToHost))])
        let planner = try models(wire, consents: consents).planner(ModelChoice(vendor: id, model: model))
        #expect(planner.info.vendor == id)
        let sent = try #require(await firstAddress(planner, wire: wire))
        #expect(sent.hasPrefix(address) || sent.contains(address), "\(sent)")
        let auth =
            wire.requests.first?.urlRequest.value(forHTTPHeaderField: "Authorization")
            ?? wire.requests.first?.urlRequest.value(forHTTPHeaderField: "x-api-key")
            ?? wire.requests.first?.urlRequest.value(forHTTPHeaderField: "x-goog-api-key")
        #expect(auth?.contains(Self.key) == true, "the key from the credential source goes with it")
    }

    @Test func geminiAnswersOnTheThousandGridAndOthersInPixels() throws {
        let consents = settingsConsents()
        agree(consents, vendor("gemini"))
        agree(consents, vendor("openai"))
        let m = models(ScriptedWire([]), consents: consents)
        #expect(try m.planner(ModelChoice(vendor: "gemini", model: "gemini-3-flash")).info.coordinates == .norm1000)
        #expect(try m.planner(ModelChoice(vendor: "openai", model: "gpt-5.2")).info.coordinates == .pixels)
    }

    @Test func nothingIsBuiltOrSentWithoutConsentForTaskContent() async throws {
        let consents = settingsConsents()
        // Agreeing to be contacted (checking a key) is not agreeing to tasks.
        agree(consents, vendor("openai"), [])
        let wire = ScriptedWire([])
        let m = models(wire, consents: consents)
        #expect(throws: ModelSetupProblem.consentNeeded) { try m.planner(ModelChoice(vendor: "openai", model: "gpt-5.2")) }
        #expect(m.judge(ModelChoice(vendor: "openai", model: "gpt-5.2"), clock: SystemSessionClock()) == nil)
        #expect(wire.requests.isEmpty)
    }

    @Test func consentForOneVendorDoesNotCoverAnother() throws {
        let consents = settingsConsents()
        agree(consents, vendor("openai"))
        let m = models(ScriptedWire([]), consents: consents)
        #expect(throws: ModelSetupProblem.consentNeeded) {
            try m.planner(ModelChoice(vendor: "anthropic", model: "claude-sonnet-5-5"))
        }
    }

    @Test func unknownVendorsAndNoChoiceAreRefused() {
        let m = models(ScriptedWire([]), consents: settingsConsents())
        #expect(throws: ModelSetupProblem.noModel) { try m.planner(nil) }
        #expect(throws: ModelSetupProblem.unknownVendor) { try m.planner(ModelChoice(vendor: "nobody", model: "x")) }
        #expect(throws: ModelSetupProblem.unknownVendor) { try m.planner(ModelChoice(vendor: "custom", model: "x")) }
    }

    @Test func theChatGPTPlanNeedsItsSignInAndBothConsents() throws {
        let consents = settingsConsents()
        let wire = ScriptedWire([])
        let choice = ModelChoice(vendor: ChatGPTEndpoints.apiVendorID, model: "gpt-5.2")
        #expect(throws: ModelSetupProblem.notSignedIn) { try models(wire, consents: consents).planner(choice) }

        let session = ChatGPTSession(consents: consents, wire: wire)
        let m = models(wire, consents: consents, chatGPT: session)
        #expect(throws: ModelSetupProblem.consentNeeded) { try m.planner(choice) }
        for scope in session.endpoints.consentScopes() { consents.grant(scope) }
        let planner = try m.planner(choice)
        #expect(planner is ChatGPTPlanner)
        #expect(planner.info.vendor == ChatGPTEndpoints.apiVendorID)
        #expect(planner.info.model == "gpt-5.2")
        #expect(wire.requests.isEmpty, "building a planner sends nothing")
    }

    @Test func theJudgeRunsOnItsOwnChoice() throws {
        let consents = settingsConsents()
        agree(consents, vendor("openai"))
        let m = models(ScriptedWire([]), consents: consents)
        #expect(m.judge(ModelChoice(vendor: "openai", model: "gpt-5.2-mini"), clock: SystemSessionClock()) is PlannerJudge)
        #expect(m.judge(nil, clock: SystemSessionClock()) == nil)
    }

    /// Every API-key planner can open its connection ahead of the first
    /// task (the app does it when the text box opens or the talk key goes
    /// down): one GET to the model list, with no user content.
    @Test(arguments: [
        ("openai", "gpt-5.2"), ("deepseek", "deepseek-chat"), ("anthropic", "claude-sonnet-5-5"),
        ("gemini", "gemini-3-flash"),
    ])
    func eachVendorsPlannerWarmsItsConnection(vendor id: String, model: String) async throws {
        let consents = settingsConsents()
        agree(consents, vendor(id))
        let wire = ScriptedWire([.json(200, "{}")])
        let planner = try models(wire, consents: consents).planner(ModelChoice(vendor: id, model: model))
        let warming = try #require(planner as? any ConnectionPrewarming)
        await warming.prewarmConnection()
        #expect(wire.requests.count == 1)
        let request = try #require(wire.requests.first).urlRequest
        #expect(request.httpMethod == "GET")
        #expect(request.httpBody == nil)
        #expect(request.url?.path.hasSuffix("/models") == true, "\(String(describing: request.url))")
    }
}
