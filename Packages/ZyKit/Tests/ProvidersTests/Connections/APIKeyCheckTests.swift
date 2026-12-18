import AppCore
import Foundation
import Testing

@testable import Providers

/// The add-key check tells a wrong key, an empty account, no network and a
/// refused region apart, from recorded vendor answers; nothing goes to the
/// network.
@Suite struct APIKeyCheckTests {
    static let openAIModels = """
        {"object":"list","data":[{"id":"gpt-6.1","object":"model"},{"id":"text-embedding-4","object":"model"},\
        {"id":"gpt-6.1-mini","object":"model"},{"id":"whisper-2","object":"model"}]}
        """
    static let qwenModels = """
        {"data":[{"id":"qwen-turbo"},{"id":"qwen3-vl-plus"},{"id":"qwen4-max"}]}
        """
    static let geminiModels = """
        {"models":[{"name":"models/gemini-3.5-flash","displayName":"Gemini 3.5 Flash",\
        "supportedGenerationMethods":["generateContent","countTokens"]},\
        {"name":"models/gemini-embedding-2","supportedGenerationMethods":["embedContent"]}]}
        """
    static let anthropicModels = """
        {"data":[{"id":"claude-opus-5-5","display_name":"Claude Opus 5.5","type":"model",\
        "capabilities":{"image_input":{"supported":true}}},\
        {"id":"claude-legacy-1","display_name":"Claude Legacy","type":"model",\
        "capabilities":{"image_input":{"supported":false}}}]}
        """

    func check(
        _ vendorID: String, _ replies: [ScriptedWire.Reply], key: String = "sk-test-0123456789abcdef",
        agreed: Bool = true
    ) async -> (KeyCheckResult, ScriptedWire) {
        let wire = ScriptedWire(replies)
        let consents = settingsConsents()
        let v = vendor(vendorID)
        if agreed { agree(consents, v, []) }
        let checker = APIKeyCheck(consents: consents, wire: wire)
        return (await checker.check(v, key: try! Secret(key)), wire)
    }

    @Test func aWorkingKeyListsModelsThatSeeTheScreenFirst() async throws {
        let (result, wire) = await check("qwen-cn", [.json(200, Self.qwenModels), .json(200, #"{"choices":[]}"#)])
        guard case .connected(let models, let probed) = result else {
            Issue.record("expected connected, got \(result)")
            return
        }
        #expect(models.map(\.model) == ["qwen3-vl-plus", "qwen4-max", "qwen-turbo"])
        #expect(models.map(\.seesImages) == [true, true, false])
        #expect(models.allSatisfy { !$0.verified })
        #expect(probed == "qwen3-vl-plus")

        // The list, then the smallest request to a model that sees images.
        #expect(wire.requests.count == 2)
        #expect(wire.requests[0].urlRequest.httpMethod == "GET")
        #expect(wire.requests[0].urlRequest.url?.path().hasSuffix("/models") == true)
        let probe = try wire.body(1)
        #expect(probe["model"] as? String == "qwen3-vl-plus")
        #expect(probe["max_tokens"] as? Int == 1)
        // Thinking off, as the vendor table says.
        #expect(probe["enable_thinking"] as? Bool == false)
        // Nothing of the user's: no images, a fixed text.
        let text = String(decoding: wire.requests[1].urlRequest.httpBody ?? Data(), as: UTF8.self)
        #expect(!text.contains("image"))
        #expect(text.contains(APIKeyCheck.probeText))
        // The key went in the auth header.
        #expect(wire.requests[0].urlRequest.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test-0123456789abcdef")
    }

    @Test func eachProtocolListsAndProbesItsOwnWay() async throws {
        let (openai, w1) = await check("openai", [.json(200, Self.openAIModels), .json(200, "{}")])
        guard case .connected(let m1, _) = openai else { Issue.record("openai: \(openai)"); return }
        #expect(m1.map(\.model) == ["gpt-6.1", "gpt-6.1-mini"], "embeddings and speech models are left out")
        #expect(w1.requests[1].urlRequest.url?.path().hasSuffix("/responses") == true)
        #expect(try w1.body(1)["store"] as? Bool == false)

        let (gemini, w2) = await check("gemini", [.json(200, Self.geminiModels), .json(200, "{}")])
        guard case .connected(let m2, _) = gemini else { Issue.record("gemini: \(gemini)"); return }
        #expect(m2.map(\.model) == ["gemini-3.5-flash"])
        #expect(m2.first?.displayName == "Gemini 3.5 Flash")
        #expect(w2.requests[0].urlRequest.url?.query()?.contains("pageSize") == true)
        #expect(w2.requests[1].urlRequest.url?.path().hasSuffix("/models/gemini-3.5-flash:generateContent") == true)
        #expect(w2.requests[0].urlRequest.value(forHTTPHeaderField: "x-goog-api-key") != nil)

        let (claude, w3) = await check("anthropic", [.json(200, Self.anthropicModels), .json(200, "{}")])
        guard case .connected(let m3, let probed) = claude else { Issue.record("claude: \(claude)"); return }
        #expect(m3.map(\.seesImages) == [true, false])
        #expect(probed == "claude-opus-5-5")
        #expect(w3.requests[0].urlRequest.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
        #expect(w3.requests[1].urlRequest.url?.path().hasSuffix("/messages") == true)
    }

    @Test func aWrongKeyIsToldApart() async {
        let openai = await check("openai", [.json(401, #"{"error":{"code":"invalid_api_key","message":"Incorrect API key"}}"#)])
        #expect(openai.0 == .failed(.wrongKey))
        #expect(openai.1.requests.count == 1, "no test request after the list refused the key")
        // Gemini says it with 400.
        let gemini = await check(
            "gemini",
            [.json(400, #"[{"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","status":"INVALID_ARGUMENT"}}]"#)])
        #expect(gemini.0 == .failed(.wrongKey))
    }

    @Test func anEmptyAccountIsToldApart() async {
        let openai = await check(
            "openai",
            [.json(200, Self.openAIModels),
             .json(429, #"{"error":{"code":"insufficient_quota","message":"You exceeded your current quota"}}"#)])
        #expect(openai.0 == .failed(.noQuota))
        let claude = await check(
            "anthropic",
            [.json(200, Self.anthropicModels),
             .json(400, #"{"type":"error","error":{"type":"invalid_request_error","message":"Your credit balance is too low to access the Anthropic API."}}"#)])
        #expect(claude.0 == .failed(.noQuota))
        let qwen = await check(
            "qwen-intl", [.json(200, Self.qwenModels), .json(400, #"{"error":{"code":"Arrearage","message":"Access denied, please make sure your account is in good standing."}}"#)])
        #expect(qwen.0 == .failed(.noQuota))
    }

    @Test func noNetworkIsToldApart() async {
        let down = await check("openai", [.fail(URLError(.notConnectedToInternet))])
        #expect(down.0 == .failed(.network))
        let timeout = await check("openai", [.json(200, Self.openAIModels), .fail(URLError(.timedOut))])
        #expect(timeout.0 == .failed(.network))
    }

    @Test func aRefusedRegionIsToldApart() async {
        let openai = await check(
            "openai",
            [.json(403, #"{"error":{"code":"unsupported_country_region_territory","message":"Country, region, or territory not supported"}}"#)])
        #expect(openai.0 == .failed(.region))
        let gemini = await check(
            "gemini",
            [.json(400, #"[{"error":{"code":400,"message":"User location is not supported for the API use.","status":"FAILED_PRECONDITION"}}]"#)])
        #expect(gemini.0 == .failed(.region))
    }

    @Test func aBusyOrPickyModelStillMeansTheKeyWorks() async {
        let busy = await check("openai", [.json(200, Self.openAIModels), .json(429, #"{"error":{"code":"rate_limit_exceeded"}}"#)])
        guard case .connected = busy.0 else { Issue.record("rate limit: \(busy.0)"); return }
        let picky = await check("openai", [.json(200, Self.openAIModels), .json(400, #"{"error":{"code":"unsupported_parameter","param":"max_output_tokens"}}"#)])
        guard case .connected = picky.0 else { Issue.record("unsupported: \(picky.0)"); return }
    }

    @Test func otherFailuresCarryOnlyACode() async {
        let odd = await check("openai", [.json(500, "<html>secret sk-abcdefghijklmnop</html>")])
        #expect(odd.0 == .failed(.other(detail: "overloaded 500")))
    }

    @Test func nothingIsSentWithoutTheUsersAgreement() async {
        let (result, wire) = await check("openai", [.json(200, Self.openAIModels)], agreed: false)
        #expect(result == .failed(.consentNeeded))
        #expect(wire.requests.isEmpty)
    }

    @Test func anAccountWithoutModelsIsSaid() async {
        let (result, _) = await check("openai", [.json(200, #"{"data":[{"id":"text-embedding-4"}]}"#)])
        #expect(result == .failed(.noModels))
    }
}
