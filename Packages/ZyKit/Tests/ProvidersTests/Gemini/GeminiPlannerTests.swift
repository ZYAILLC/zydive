import AppCore
import Foundation
import Testing
import TestSupport

@testable import Providers

/// The Gemini planner: what it sends, what it makes of the sample streams
/// (cut anywhere) and error bodies, retries and the thinking fallback. No
/// network: a scripted wire.
@Suite struct GeminiPlannerTests {
    // MARK: the request

    @Test func sendsTheKeyInAHeaderAndOneUserTurnWithTheImageFirst() async throws {
        let wire = ScriptedWire([try geminiStream("completed")])
        let result = await Collected.of(geminiPlanner(wire).stream(planRequest()))
        #expect(result.finished)
        let request = try #require(wire.requests.first).urlRequest
        #expect(request.httpMethod == "POST")
        #expect(
            request.url?.absoluteString
                == "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.8-flash:streamGenerateContent?alt=sse")
        #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == geminiTestKey)
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(!(request.url?.absoluteString.contains(geminiTestKey) ?? true), "the key never goes in the address")
        #expect(request.value(forHTTPHeaderField: "Accept") == "text/event-stream")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")

        let body = try wire.body()
        #expect(Set(body.keys) == ["systemInstruction", "contents", "generationConfig"])
        let system = try #require((body["systemInstruction"] as? [String: Any])?["parts"] as? [[String: Any]])
        #expect(system.map { $0["text"] as? String } == ["You operate a Mac. Reply with command lines."])
        let contents = try #require(body["contents"] as? [[String: Any]])
        #expect(contents.count == 1)
        #expect(contents[0]["role"] as? String == "user")
        let parts = try #require(contents[0]["parts"] as? [[String: Any]])
        #expect(parts.count == 2)
        let image = try #require(parts[0]["inlineData"] as? [String: Any])
        #expect(image["mimeType"] as? String == "image/jpeg")
        #expect(image["data"] as? String == FakeScreen.placeholderBytes(seq: 7).base64EncodedString())
        #expect(parts[1]["text"] as? String == "Task: open the file menu.")
        let generation = try #require(body["generationConfig"] as? [String: Any])
        #expect(generation["maxOutputTokens"] as? Int == 4096)
        #expect(generation["candidateCount"] as? Int == 1)
        #expect(generation["temperature"] == nil, "Gemini 3 and later keep their default temperature")
        #expect((generation["thinkingConfig"] as? [String: Any])?["thinkingLevel"] as? String == "low")
        #expect((generation["thinkingConfig"] as? [String: Any])?["thinkingBudget"] == nil)
        #expect(body["tools"] == nil)
    }

    @Test func coordinatesAreAlwaysOnTheThousandGridAndTheModelsPrefixIsDropped() async throws {
        let v = vendor("gemini")
        let wire = ScriptedWire([try geminiStream("completed")])
        let info = ModelInfo(
            vendor: "gemini", model: "models/gemini-2.5-flash", displayName: "Gemini 2.5 Flash", seesImages: true,
            coordinates: .pixels)
        let planner = GeminiPlanner(
            info: info, vendor: v, transport: agreedTransport(v, wire: wire, key: geminiTestKey),
            options: .apiKey(vendor: v, model: info.model))
        #expect(planner.info.coordinates == .norm1000)
        #expect(planner.info.model == "gemini-2.5-flash")
        _ = await Collected.of(planner.stream(planRequest()))
        #expect(wire.requests.first?.urlRequest.url?.path().hasSuffix("/models/gemini-2.5-flash:streamGenerateContent") == true)
        let generation = try #require(try wire.body()["generationConfig"] as? [String: Any])
        #expect((generation["thinkingConfig"] as? [String: Any])?["thinkingBudget"] as? Int == 0)
        #expect((generation["thinkingConfig"] as? [String: Any])?["thinkingLevel"] == nil)
        #expect(generation["temperature"] as? Double == 0.2)
    }

    @Test func withoutAFrameSendsTextOnlyAndDoesNotDeclareScreenshots() async throws {
        let consents = settingsConsents()
        let v = vendor("gemini")
        agree(consents, v, ConsentCategory.task.subtracting([.screenshots]))
        let wire = ScriptedWire([try geminiStream("completed")])
        let transport = ProviderTransport(consents: consents, credentials: FakeCredentials(["gemini": geminiTestKey]), wire: wire)
        let planner = GeminiPlanner(
            info: geminiModel, vendor: v, transport: transport, options: .apiKey(vendor: v, model: geminiModel.model))
        let result = await Collected.of(planner.stream(planRequest(frame: false)))
        #expect(result.finished)
        let parts = try #require(((try wire.body()["contents"] as? [[String: Any]])?.first)?["parts"] as? [[String: Any]])
        #expect(parts.count == 1)
        #expect(parts[0]["text"] as? String == "Task: open the file menu.")
        // With a frame the same consent is not enough: nothing goes out.
        let again = await Collected.of(planner.stream(planRequest(frame: true)))
        #expect(again.error is TransportRefusal)
        #expect(wire.requests.count == 1)
    }

    @Test func withoutConsentOrKeyNothingIsSent() async {
        let v = vendor("gemini")
        let wire = ScriptedWire([.sse("data: {}\n\n")])
        let noConsent = ProviderTransport(consents: settingsConsents(), credentials: FakeCredentials(["gemini": geminiTestKey]), wire: wire)
        let first = await Collected.of(
            GeminiPlanner(info: geminiModel, vendor: v, transport: noConsent, options: .apiKey(vendor: v, model: "gemini-4-carbon"))
                .stream(planRequest()))
        #expect(first.error is TransportRefusal)

        let consents = settingsConsents()
        agree(consents, v)
        let noKey = ProviderTransport(consents: consents, credentials: FakeCredentials([:]), wire: wire)
        let second = await Collected.of(
            GeminiPlanner(info: geminiModel, vendor: v, transport: noKey, options: .apiKey(vendor: v, model: "gemini-4-carbon"))
                .stream(planRequest()))
        #expect(second.error as? TransportRefusal == .missingKey)
        #expect(wire.requests.isEmpty)
    }

    @Test(arguments: ["../files", "gemini-4:generateContent", "gemini 4", "gemini-4?key=x", ".hidden", "", "模型"])
    func aModelNameThatCouldChangeTheAddressIsRefusedBeforeSending(_ name: String) async {
        let v = vendor("gemini")
        let wire = ScriptedWire([.sse("data: {}\n\n")])
        let info = ModelInfo(vendor: "gemini", model: name, displayName: "x", seesImages: true, coordinates: .norm1000)
        let planner = GeminiPlanner(
            info: info, vendor: v, transport: agreedTransport(v, wire: wire, key: geminiTestKey),
            options: .apiKey(vendor: v, model: name))
        let result = await Collected.of(planner.stream(planRequest()))
        #expect(result.providerError?.kind == .modelUnavailable)
        #expect(wire.requests.isEmpty)
    }

    @Test func aNameTheRulesDoNotKnowTakesTheVendorTablesSetting() throws {
        var v = vendor("gemini")
        v.thinking.byModelPrefix["learnlm-"] = .object([
            "generationConfig": .object(["thinkingConfig": .object(["thinkingLevel": .string("low")])])
        ])
        let known = GeminiOptions.apiKey(vendor: v, model: "learnlm-3-flash")
        #expect(known.thinkingConfig == ["thinkingLevel": .string("low")])
        #expect(known.temperature == nil)
        let unknown = GeminiOptions.apiKey(vendor: v, model: "some-other-model")
        #expect(unknown.thinkingConfig == nil)
        // A name the rules know is not overridden by a broader prefix in the table.
        let pro = GeminiOptions.apiKey(vendor: vendor("gemini"), model: "gemini-3-pro-preview")
        #expect(pro.thinkingConfig == ["thinkingLevel": .string("low")])
    }

    // MARK: recorded samples

    @Test func aCompletedSampleGivesItsTextAndUsage() async throws {
        let wire = ScriptedWire([try geminiStream("completed")])
        let result = await Collected.of(geminiPlanner(wire).stream(planRequest()))
        #expect(result.error == nil)
        #expect(result.finished)
        #expect(result.text == "click 512 288\ntype \"你好，世界\"\nsay 已完成 ✅\ndone")
        #expect(result.pieces.count == 5)
        // Thinking tokens count as output; only the final usage is passed on.
        #expect(result.usage == [TokenUsage(input: 1290, output: 60, cachedInput: 1024)])
    }

    @Test func thoughtSummariesAreSkippedAndAMultiLineEventCompletes() async throws {
        let wire = ScriptedWire([try geminiStream("lf-thoughts")])
        let result = await Collected.of(geminiPlanner(wire).stream(planRequest()))
        #expect(result.error == nil)
        #expect(result.finished)
        #expect(result.text == "scroll down 3\ndone")
        #expect(!result.text.contains("toolbar"))
        #expect(result.usage == [TokenUsage(input: 800, output: 7)])
    }

    @Test(arguments: [
        "completed", "lf-thoughts", "truncated", "max-tokens", "safety", "prompt-blocked", "error-midstream", "malformed",
    ])
    func samplesCutAtRandomGiveTheSameResult(_ name: String) async throws {
        let data = try geminiSample(name)
        let whole = await Collected.of(geminiPlanner(ScriptedWire([.sse(data, cuts: [])]), options: noRetry).stream(planRequest()))
        var random = SplitMix(state: UInt64(name.utf8.count) &* 104_729)
        for _ in 0..<60 {
            let cuts = (0..<Int.random(in: 1...40, using: &random)).map { _ in Int.random(in: 1..<data.count, using: &random) }
            let result = await Collected.of(
                geminiPlanner(ScriptedWire([.sse(data, cuts: cuts)]), options: noRetry).stream(planRequest()))
            #expect(result.text == whole.text, "cuts \(cuts.sorted())")
            #expect(result.finished == whole.finished)
            #expect(result.usage == whole.usage)
            #expect(result.providerError?.kind == whole.providerError?.kind)
            #expect(result.providerError?.code == whole.providerError?.code)
        }
    }

    @Test func aStreamThatEndsWithoutAFinishReasonIsTruncated() async throws {
        let wire = ScriptedWire([try geminiStream("truncated")])
        let result = await Collected.of(geminiPlanner(wire).stream(planRequest()))
        #expect(result.text == "click 10 20\ntype \"hel")
        #expect(!result.finished)
        #expect(result.providerError?.kind == .truncated)
        #expect(wire.requests.count == 1, "text had arrived: no retry")
    }

    @Test func maxTokensKeepsTheLastPieceOfTextAndIsTruncated() async throws {
        let wire = ScriptedWire([try geminiStream("max-tokens")])
        let result = await Collected.of(geminiPlanner(wire).stream(planRequest()))
        #expect(result.text == "click 100 200\nscroll do")
        #expect(!result.finished)
        #expect(result.providerError?.kind == .truncated)
        #expect(wire.requests.count == 1)
    }

    @Test func maxTokensBeforeAnyTextKeepsItsCode() async throws {
        let event = #"data: {"candidates":[{"content":{"parts":[],"role":"model"},"finishReason":"MAX_TOKENS","index":0}]}"#
        let result = await Collected.of(geminiPlanner(ScriptedWire([.sse(event + "\n\n")]), options: noRetry).stream(planRequest()))
        #expect(result.providerError?.kind == .truncated)
        #expect(result.providerError?.code == "max_tokens")
    }

    @Test(arguments: [
        ("safety", ProviderError.Kind.refused, "safety"),
        ("prompt-blocked", .refused, "prompt_blocked_prohibited_content"),
        ("error-midstream", .overloaded, "UNAVAILABLE"),
        ("error-first", .overloaded, "INTERNAL"),
        ("malformed", .badReply, "malformed_response"),
    ])
    func errorSamplesBecomeTheirKinds(_ name: String, _ kind: ProviderError.Kind, _ code: String) async throws {
        let wire = ScriptedWire([try geminiStream(name, headers: ["x-goog-request-id": "goog-req-42"])])
        let result = await Collected.of(geminiPlanner(wire, options: noRetry).stream(planRequest()))
        #expect(!result.finished)
        #expect(result.providerError?.kind == kind)
        #expect(result.providerError?.code == code)
        #expect(result.providerError?.requestID == "goog-req-42")
    }

    @Test func aRefusalKeepsNoneOfTheModelsWords() async throws {
        let event = #"data: {"candidates":[{"content":{"parts":[{"text":"I will not click the secret button"}],"role":"model"},"finishReason":"SAFETY","index":0}]}"#
        let result = await Collected.of(geminiPlanner(ScriptedWire([.sse(event + "\n\n")])).stream(planRequest()))
        #expect(result.text.isEmpty)
        #expect(result.providerError?.kind == .refused)
        #expect(!String(describing: result.error as Any).contains("secret"))
    }

    @Test func anEventThatIsNotJSONIsABadReply() async {
        let result = await Collected.of(geminiPlanner(ScriptedWire([.sse("data: {not json\n\n")]), options: noRetry).stream(planRequest()))
        #expect(result.providerError?.kind == .badReply)
    }

    @Test func aReplyThatIsNotAnEventStreamIsABadReply() async {
        let wire = ScriptedWire([.response(status: 200, headers: ["content-type": "text/html"], pieces: [Data("<html>sign in</html>".utf8)])])
        let result = await Collected.of(geminiPlanner(wire, options: noRetry).stream(planRequest()))
        #expect(result.providerError?.kind == .badReply)
    }

    // MARK: HTTP errors

    @Test(arguments: [
        ("api-key-invalid", 400, ProviderError.Kind.unauthorized, "API_KEY_INVALID"),
        ("location", 400, .forbidden(region: true), "FAILED_PRECONDITION"),
        ("rate-limit-minute", 429, .rateLimited(retryAfter: 3), "RESOURCE_EXHAUSTED"),
        ("rate-limit-day", 429, .quotaExceeded, "RESOURCE_EXHAUSTED"),
        ("prepay-depleted", 402, .quotaExceeded, "RESOURCE_EXHAUSTED"),
        ("model-not-found", 404, .modelUnavailable, "NOT_FOUND"),
        ("permission-denied", 403, .unauthorized, "PERMISSION_DENIED"),
        ("overloaded", 503, .overloaded, "UNAVAILABLE"),
        ("thinking-level", 400, .unsupported(param: "generationConfig.thinkingConfig"), "INVALID_ARGUMENT"),
        ("bad-field", 400, .unsupported(param: "generation_config"), "INVALID_ARGUMENT"),
    ])
    func errorBodiesBecomeTheirKinds(_ name: String, _ status: Int, _ kind: ProviderError.Kind, _ code: String) async throws {
        let wire = ScriptedWire([.json(status, try geminiErrorBody(name), headers: ["x-goog-request-id": "goog-req-7"])])
        var options = noRetry
        options.retryWithoutThinking = false
        let result = await Collected.of(geminiPlanner(wire, options: options).stream(planRequest()))
        let error = try #require(result.providerError)
        #expect(error.kind == kind)
        #expect(error.code == code)
        #expect(error.status == status)
        #expect(error.requestID == "goog-req-7")
        #expect(error.message?.isEmpty == false)
        #expect(wire.requests.count == 1)
    }

    @Test func aGeminiErrorListWithoutSSEIsReadToo() async throws {
        let body = "[" + (try geminiErrorBody("api-key-invalid")) + "]"
        let result = await Collected.of(geminiPlanner(ScriptedWire([.json(400, body)]), options: noRetry).stream(planRequest()))
        #expect(result.providerError?.kind == .unauthorized)
    }

    @Test func aBodyThatIsNotGeminisGoesToTheGenericClassifier() async {
        let wire = ScriptedWire([.response(status: 502, headers: ["content-type": "text/html"], pieces: [Data("<html>Bad gateway</html>".utf8)])])
        let result = await Collected.of(geminiPlanner(wire, options: noRetry).stream(planRequest()))
        #expect(result.providerError?.kind == .overloaded)
        #expect(result.providerError?.status == 502)
    }

    @Test func anEchoedKeyReachesNeitherTheErrorNorTheLog() async throws {
        let key = "AIzaSyFAKEfakeFAKEfakeFAKEfake0000000000"
        let sink = MemoryLogSink()
        let log = AppLog(sink: sink)
        let body = #"{"error":{"code":400,"message":"API key not valid: \#(key). Please pass a valid API key.","status":"INVALID_ARGUMENT","details":[{"@type":"type.googleapis.com/google.rpc.ErrorInfo","reason":"API_KEY_INVALID"}]}}"#
        let v = vendor("gemini")
        let wire = ScriptedWire([.json(400, body)])
        let planner = GeminiPlanner(
            info: geminiModel, vendor: v, transport: agreedTransport(v, wire: wire, key: key, log: log),
            options: .apiKey(vendor: v, model: geminiModel.model), log: log, sleep: { _ in })
        let result = await Collected.of(planner.stream(planRequest()))
        let error = try #require(result.providerError)
        #expect(error.kind == .unauthorized)
        #expect(!String(describing: error).contains(key))
        #expect(!String(describing: error).contains("AIzaSy"))
        #expect(sink.lines.contains("provider_error"))
        #expect(!sink.lines.contains("AIzaSy"))
        #expect(wire.requests.count == 1, "a bad key is not retried")
    }

    // MARK: retries

    @Test func aPerMinuteLimitWaitsGeminisDelayThenSucceeds() async throws {
        let sleeper = RecordingSleeper()
        let wire = ScriptedWire([.json(429, try geminiErrorBody("rate-limit-minute")), try geminiStream("completed")])
        let result = await Collected.of(geminiPlanner(wire, sleeper: sleeper).stream(planRequest()))
        #expect(result.finished)
        #expect(sleeper.recorded == [3])
        #expect(wire.requests.count == 2)
    }

    @Test func aDailyQuotaIsNotRetried() async throws {
        let wire = ScriptedWire([.json(429, try geminiErrorBody("rate-limit-day")), try geminiStream("completed")])
        let result = await Collected.of(geminiPlanner(wire).stream(planRequest()))
        #expect(result.providerError?.kind == .quotaExceeded)
        #expect((result.error as? any PlannerFailureReporting)?.plannerFailure == .quota)
        #expect(wire.requests.count == 1)
    }

    @Test func anErrorEventBeforeTextIsRetriedOnceButNotAfterText() async throws {
        let first = ScriptedWire([try geminiStream("error-first"), try geminiStream("completed")])
        #expect(await Collected.of(geminiPlanner(first).stream(planRequest())).finished)
        #expect(first.requests.count == 2)

        let after = ScriptedWire([try geminiStream("error-midstream"), try geminiStream("completed")])
        let result = await Collected.of(geminiPlanner(after).stream(planRequest()))
        #expect(result.text == "click 5 5\n")
        #expect(result.providerError?.kind == .overloaded)
        #expect(after.requests.count == 1)
    }

    // MARK: thinking fallback

    @Test func aRefusedThinkingSettingIsDroppedOnceAndRemembered() async throws {
        let sink = MemoryLogSink()
        let wire = ScriptedWire([
            .json(400, try geminiErrorBody("thinking-level")), try geminiStream("completed"), try geminiStream("completed"),
        ])
        let planner = geminiPlanner(wire, model: "gemini-3.6-flash", log: AppLog(sink: sink))
        let first = await Collected.of(planner.stream(planRequest()))
        #expect(first.finished)
        #expect(first.text.hasPrefix("click 512 288"))
        #expect(wire.requests.count == 2)
        #expect(try thinkingConfig(wire, 0)?["thinkingLevel"] as? String == "minimal")
        #expect(try thinkingConfig(wire, 1) == nil)
        #expect(sink.lines.contains("provider_thinking_dropped"))

        // The next round sends no thinking setting at once.
        let second = await Collected.of(planner.stream(planRequest()))
        #expect(second.finished)
        #expect(wire.requests.count == 3)
        #expect(try thinkingConfig(wire, 2) == nil)
    }

    @Test func whenTheRetryAlsoFailsTheErrorStandsAndNothingIsRemembered() async throws {
        let wire = ScriptedWire([
            .json(400, try geminiErrorBody("bad-field")), .json(400, try geminiErrorBody("bad-field")),
            try geminiStream("completed"),
        ])
        let planner = geminiPlanner(wire, model: "gemini-4-neon")
        let first = await Collected.of(planner.stream(planRequest()))
        #expect(first.providerError?.kind == .unsupported(param: "generation_config"))
        #expect(wire.requests.count == 2)
        _ = await Collected.of(planner.stream(planRequest()))
        #expect(try thinkingConfig(wire, 2)?["thinkingLevel"] as? String == "low")
    }

    @Test func aBadRequestWithoutAThinkingSettingIsNotSentAgain() async throws {
        let wire = ScriptedWire([.json(400, try geminiErrorBody("bad-field")), try geminiStream("completed")])
        let result = await Collected.of(geminiPlanner(wire, model: "gemini-2.5-pro").stream(planRequest()))
        #expect(result.providerError?.kind == .unsupported(param: "generation_config"))
        #expect(wire.requests.count == 1)
        #expect(try thinkingConfig(wire, 0) == nil)
    }

    @Test func theRequestWithoutThinkingIsNotRetriedAgain() async throws {
        let sleeper = RecordingSleeper()
        let wire = ScriptedWire([
            .json(400, try geminiErrorBody("thinking-level")), .json(503, try geminiErrorBody("overloaded")),
            try geminiStream("completed"),
        ])
        let result = await Collected.of(geminiPlanner(wire, model: "gemini-3.6-flash", sleeper: sleeper).stream(planRequest()))
        #expect(result.providerError?.kind == .overloaded)
        #expect(wire.requests.count == 2, "at most two requests per round")
        #expect(sleeper.recorded.isEmpty)
    }

    // MARK: helpers

    var noRetry: GeminiOptions {
        var o = GeminiOptions.apiKey(vendor: vendor("gemini"), model: geminiModel.model)
        o.retry = .never
        return o
    }

    func thinkingConfig(_ wire: ScriptedWire, _ index: Int) throws -> [String: Any]? {
        (try wire.body(index)["generationConfig"] as? [String: Any])?["thinkingConfig"] as? [String: Any]
    }
}

let geminiTestKey = "gemini-test-key-0000000000000000"

let geminiModel = ModelInfo(
    vendor: "gemini", model: "gemini-3.8-flash", displayName: "Gemini 3.8 Flash", seesImages: true, coordinates: .norm1000)

/// A Gemini planner over `wire` with Gemini's vendor entry.
func geminiPlanner(
    _ wire: any NetworkWire, model: String? = nil, options: GeminiOptions? = nil,
    sleeper: RecordingSleeper = RecordingSleeper(), log: AppLog? = nil
) -> GeminiPlanner {
    let v = vendor("gemini")
    let info = ModelInfo(
        vendor: "gemini", model: model ?? geminiModel.model, displayName: "Gemini", seesImages: true, coordinates: .norm1000)
    return GeminiPlanner(
        info: info, vendor: v, transport: agreedTransport(v, wire: wire, key: geminiTestKey, log: log),
        options: options ?? .apiKey(vendor: v, model: info.model), log: log, sleep: sleeper.sleep)
}

/// A sample stream from `fixtures/gemini`.
func geminiSample(_ name: String) throws -> Data {
    try Fixtures.data("gemini/\(name).sse", in: Bundle.module)
}

func geminiStream(_ name: String, headers: [String: String] = [:]) throws -> ScriptedWire.Reply {
    .sse(String(decoding: try geminiSample(name), as: UTF8.self), headers: headers)
}

/// An error body from `fixtures/gemini/errors`.
func geminiErrorBody(_ name: String) throws -> String {
    String(decoding: try Fixtures.data("gemini/errors/\(name).json", in: Bundle.module), as: UTF8.self)
}
