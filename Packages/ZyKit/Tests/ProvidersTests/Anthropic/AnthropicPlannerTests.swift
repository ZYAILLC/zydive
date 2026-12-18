import AppCore
import Foundation
import Synchronization
import Testing
import TestSupport

@testable import Providers

/// The Anthropic Messages planner: what it sends, and what it makes of the
/// sample streams (cut anywhere), errors, retries and refused fields. No
/// network: a scripted wire.
@Suite struct AnthropicPlannerTests {
    // MARK: the request

    @Test func sendsACachedSystemPromptAndOneUserMessageWithTheImageBeforeTheText() async throws {
        let wire = ScriptedWire([.sse(try anthropicText("completed"))])
        _ = await Collected.of(anthropicPlanner(wire).stream(planRequest()))
        let request = try #require(wire.requests.first).urlRequest
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "sk-test-planner-0000000000000000")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
        #expect(request.value(forHTTPHeaderField: "anthropic-beta") == "server-side-fallback-2026-07-01")
        #expect(request.value(forHTTPHeaderField: "Accept") == "text/event-stream")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")

        let body = try wire.body()
        #expect(body["model"] as? String == "claude-opus-5-5")
        #expect(body["max_tokens"] as? Int == 8192)
        #expect(body["stream"] as? Bool == true)
        let system = try #require(body["system"] as? [[String: Any]])
        #expect(system.count == 1)
        #expect(system[0]["type"] as? String == "text")
        #expect(system[0]["text"] as? String == "You operate a Mac. Reply with command lines.")
        #expect((system[0]["cache_control"] as? [String: Any])?["type"] as? String == "ephemeral")

        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(messages.count == 1)
        #expect(messages[0]["role"] as? String == "user")
        let content = try #require(messages[0]["content"] as? [[String: Any]])
        #expect(content.map { $0["type"] as? String } == ["image", "text"])
        let source = try #require(content[0]["source"] as? [String: Any])
        #expect(source["type"] as? String == "base64")
        #expect(source["media_type"] as? String == "image/jpeg")
        #expect(source["data"] as? String == FakeScreen.placeholderBytes(seq: 7).base64EncodedString())
        #expect(content[1]["text"] as? String == "Task: open the file menu.")

        // The lowest thinking setting for the model, the refusal fallback,
        // and nothing the current models refuse.
        #expect((body["output_config"] as? [String: Any])?["effort"] as? String == "low")
        #expect(body["fallbacks"] as? String == "default")
        for refused in ["temperature", "top_p", "top_k", "thinking", "tools", "tool_choice"] {
            #expect(body[refused] == nil, "\(refused)")
        }
    }

    @Test func withoutAFrameSendsTextOnlyAndDoesNotDeclareScreenshots() async throws {
        let consents = settingsConsents()
        let v = vendor("anthropic")
        agree(consents, v, ConsentCategory.task.subtracting([.screenshots]))
        let wire = ScriptedWire([.sse(try anthropicText("completed"))])
        let transport = ProviderTransport(
            consents: consents, credentials: FakeCredentials(["anthropic": "sk-ant-test-x"]), wire: wire)
        let planner = AnthropicPlanner(
            info: claudeModel, vendor: v, transport: transport, options: .apiKey(vendor: v, model: claudeModel.model))
        let result = await Collected.of(planner.stream(planRequest(frame: false)))
        #expect(result.finished)
        let content = try #require(
            (try wire.body()["messages"] as? [[String: Any]])?.first?["content"] as? [[String: Any]])
        #expect(content.map { $0["type"] as? String } == ["text"])
        // With a frame the same consent is not enough: nothing goes out.
        let again = await Collected.of(planner.stream(planRequest(frame: true)))
        #expect(again.error is TransportRefusal)
        #expect(wire.requests.count == 1)
    }

    @Test func anEmptySystemPromptIsLeftOutAndAnEmptyContextLeavesTheImageAlone() throws {
        let request = PlanRequest(instructions: "", context: "", frame: FakeScreen.frame(seq: 1), table: nil, userLanguage: "en")
        let options = AnthropicOptions.apiKey(vendor: vendor("anthropic"), model: "claude-opus-5-5")
        let body = try decoded(AnthropicPlanner.body(for: request, model: "claude-opus-5-5", options: options))
        #expect(body["system"] == nil)
        let content = try #require((body["messages"] as? [[String: Any]])?.first?["content"] as? [[String: Any]])
        #expect(content.map { $0["type"] as? String } == ["image"])
    }

    @Test(arguments: [
        ("claude-fable-5-2", true, true),
        ("claude-opus-5-5", true, true),
        ("claude-sonnet-5-5", true, true),
        ("claude-haiku-5-5", true, false),
        ("claude-opus-4-8", true, false),
        ("claude-haiku-4-5", false, false),
        ("claude-3-unknown", false, false),
    ])
    func eachModelGetsItsLowestThinkingSettingAndTheFallbackWhereOffered(
        _ model: String, _ lowEffort: Bool, _ fallback: Bool
    ) throws {
        let options = AnthropicOptions.apiKey(vendor: vendor("anthropic"), model: model)
        let body = try decoded(AnthropicPlanner.body(for: planRequest(), model: model, options: options))
        #expect(((body["output_config"] as? [String: Any])?["effort"] as? String == "low") == lowEffort)
        #expect((body["fallbacks"] as? String == "default") == fallback)
        #expect(body["thinking"] == nil, "current models think adaptively when the field is left out")
        #expect((AnthropicPlanner.headers(options: options, optional: true)["anthropic-beta"] != nil) == fallback)
        #expect(options.apiVersion == "2026-10-21")
    }

    @Test func aServerThatCopiesTheProtocolGetsTheLongStandingVersionAndNoFallback() async throws {
        let v = try bundledCatalog.custom(address: "https://proxy.example.com/anthropic", protocol: .anthropicMessages)
        let options = AnthropicOptions.apiKey(vendor: v, model: "claude-opus-5-5")
        #expect(options.apiVersion == "2023-06-01")
        #expect(!options.refusalFallback)
        let wire = ScriptedWire([.sse(try anthropicText("completed"))])
        let planner = AnthropicPlanner(
            info: claudeModel, vendor: v, transport: agreedTransport(v, wire: wire), options: options)
        #expect(await Collected.of(planner.stream(planRequest())).finished)
        let request = try #require(wire.requests.first).urlRequest
        #expect(request.url?.absoluteString == "https://proxy.example.com/anthropic/messages")
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
        #expect(request.value(forHTTPHeaderField: "anthropic-beta") == nil)
        #expect(try wire.body()["fallbacks"] == nil)
    }

    @Test func aListedModelWithoutEffortGetsNoEffortField() throws {
        let listed = AnthropicModel(id: "claude-opus-5-5", displayName: "Claude Opus 5.5", seesImages: true, effortLevels: [])
        let options = AnthropicOptions.apiKey(vendor: vendor("anthropic"), model: "claude-opus-5-5", listed: listed)
        #expect(options.extraFields["output_config"] == nil)
        let full = AnthropicModel(
            id: "claude-opus-5-5", displayName: "Claude Opus 5.5", seesImages: true, effortLevels: ["low", "high"])
        let kept = AnthropicOptions.apiKey(vendor: vendor("anthropic"), model: "claude-opus-5-5", listed: full)
        #expect(kept.extraFields["output_config"] == .object(["effort": .string("low")]))
    }

    @Test func extraFieldsNeverReplaceThePlannersOwnAndSamplingFieldsAreDropped() throws {
        let options = AnthropicOptions(
            maxTokens: 300, apiVersion: AnthropicOptions.currentAPIVersion,
            extraFields: [
                "temperature": .number(0.2), "top_p": .number(0.9), "top_k": .number(5), "model": .string("other"),
                "stream": .bool(false), "max_tokens": .number(1), "fallbacks": .string("x"),
                "metadata": .object(["user_id": .string("anon")]),
            ])
        let body = try decoded(AnthropicPlanner.body(for: planRequest(), model: "claude-opus-5-5", options: options))
        #expect(body["temperature"] == nil)
        #expect(body["top_p"] == nil)
        #expect(body["top_k"] == nil)
        #expect(body["model"] as? String == "claude-opus-5-5")
        #expect(body["stream"] as? Bool == true)
        #expect(body["max_tokens"] as? Int == 300)
        #expect(body["fallbacks"] == nil)
        #expect((body["metadata"] as? [String: Any])?["user_id"] as? String == "anon")
        // On the long-standing version a vendor-table sampling field still goes out.
        var old = options
        old.apiVersion = AnthropicOptions.compatibleAPIVersion
        let oldBody = try decoded(AnthropicPlanner.body(for: planRequest(), model: "m", options: old))
        #expect(oldBody["temperature"] as? Double == 0.2)
    }

    // MARK: recorded samples

    @Test func aCompletedSampleGivesItsTextAndUsageAndSkipsThinking() async throws {
        let wire = ScriptedWire([.sse(try anthropicText("completed"))])
        let result = await Collected.of(anthropicPlanner(wire).stream(planRequest()))
        #expect(result.error == nil)
        #expect(result.finished)
        #expect(result.text == "click 412 230\ntype \"你好，世界\"\nsay 已完成 ✅\ndone")
        #expect(result.pieces.count == 6)
        // Plain input, cache writes and cache reads together; reads also as cached.
        #expect(result.usage == [TokenUsage(input: 486 + 0 + 1024, output: 38, cachedInput: 1024)])
    }

    @Test func aCRLFSampleWithACommentAndAMultiLineEventCompletes() async throws {
        let wire = ScriptedWire([.sse(try anthropicText("crlf-multiline"))])
        let result = await Collected.of(anthropicPlanner(wire).stream(planRequest()))
        #expect(result.error == nil)
        #expect(result.finished)
        #expect(result.text == "scroll down 3\ndone")
        #expect(result.usage == [TokenUsage(input: 900, output: 12)])
    }

    @Test func aDeclineBeforeOutputThatFellBackGivesTheFallbackModelsReply() async throws {
        let wire = ScriptedWire([.sse(try anthropicText("fallback"))])
        let result = await Collected.of(anthropicPlanner(wire).stream(planRequest()))
        #expect(result.finished)
        #expect(result.text == "click 7 8\ndone")
    }

    static let samples = [
        "completed", "crlf-multiline", "fallback", "interrupted", "overloaded", "error-midstream", "refusal",
        "max-tokens",
    ]

    @Test(arguments: samples)
    func samplesCutAtRandomGiveTheSameResult(_ name: String) async throws {
        let data = try anthropicSample(name)
        let whole = await Collected.of(anthropicPlanner(ScriptedWire([.sse(data, cuts: [])]), options: noRetry).stream(planRequest()))
        var random = SplitMix(state: UInt64(name.utf8.count) &* 104_729)
        for _ in 0..<60 {
            let cuts = (0..<Int.random(in: 1...40, using: &random)).map { _ in Int.random(in: 1..<data.count, using: &random) }
            let wire = ScriptedWire([.sse(data, cuts: cuts)])
            let result = await Collected.of(anthropicPlanner(wire, options: noRetry).stream(planRequest()))
            #expect(result.text == whole.text, "cuts \(cuts.sorted())")
            #expect(result.finished == whole.finished)
            #expect(result.usage == whole.usage)
            #expect(result.providerError?.kind == whole.providerError?.kind)
        }
    }

    @Test func aSampleSentOneByteAtATimeGivesTheSameResult() async throws {
        let data = try anthropicSample("completed")
        let wire = ScriptedWire([.sse(data, cuts: Array(1..<data.count))])
        let result = await Collected.of(anthropicPlanner(wire).stream(planRequest()))
        #expect(result.finished)
        #expect(result.text == "click 412 230\ntype \"你好，世界\"\nsay 已完成 ✅\ndone")
    }

    @Test func aStreamInterruptedBeforeMessageStopIsTruncatedAndNotRetriedAfterText() async throws {
        let wire = ScriptedWire([.sse(try anthropicText("interrupted")), .sse(try anthropicText("completed"))])
        let result = await Collected.of(anthropicPlanner(wire).stream(planRequest()))
        #expect(result.text == "click 10 20\nclick 30")
        #expect(!result.finished)
        #expect(result.providerError?.kind == .truncated)
        #expect(wire.requests.count == 1, "text had arrived: no retry")
    }

    @Test func aDroppedConnectionAfterTextIsAnErrorNotASuccess() async throws {
        let wire = ScriptedWire([
            .response(
                status: 200,
                pieces: [Data(#"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"click 1 1\n"}}"#.utf8), Data("\n\n".utf8)],
                thenFail: URLError(.networkConnectionLost))
        ])
        let result = await Collected.of(anthropicPlanner(wire).stream(planRequest()))
        #expect(result.text == "click 1 1\n")
        #expect(!result.finished)
        #expect(result.providerError?.kind == .network)
        #expect(wire.requests.count == 1)
    }

    @Test(arguments: [
        ("overloaded", ProviderError.Kind.overloaded, "overloaded_error"),
        ("error-midstream", .overloaded, "api_error"),
        ("refusal", .refused, "refusal"),
        ("max-tokens", .truncated, "max_tokens"),
    ])
    func errorSamplesBecomeTheirKinds(_ name: String, _ kind: ProviderError.Kind, _ code: String) async throws {
        let wire = ScriptedWire([.sse(try anthropicText(name), headers: ["request-id": "req_011abc"])])
        let result = await Collected.of(anthropicPlanner(wire, options: noRetry).stream(planRequest()))
        #expect(!result.finished)
        #expect(result.providerError?.kind == kind)
        #expect(result.providerError?.code == code)
        #expect(result.providerError?.requestID == "req_011abc")
    }

    @Test func aRefusalKeepsNoneOfTheModelsWordsInTheError() async throws {
        let wire = ScriptedWire([.sse(try anthropicText("refusal"))])
        let result = await Collected.of(anthropicPlanner(wire).stream(planRequest()))
        let error = try #require(result.providerError)
        #expect(error.kind == .refused)
        #expect(error.message == nil)
        #expect(!error.description.contains("help"))
        #expect((result.error as? any PlannerFailureReporting)?.plannerFailure == .fatal)
    }

    @Test func aReplyThatIsNotAnEventStreamIsABadReply() async {
        let wire = ScriptedWire([.response(status: 200, headers: ["content-type": "text/html"], pieces: [Data("<html>login</html>".utf8)])])
        let result = await Collected.of(anthropicPlanner(wire, options: noRetry).stream(planRequest()))
        #expect(result.providerError?.kind == .badReply)
    }

    @Test func anEventThatIsNotJSONIsABadReply() async {
        let wire = ScriptedWire([.sse("event: content_block_delta\ndata: {not json\n\n")])
        let result = await Collected.of(anthropicPlanner(wire, options: noRetry).stream(planRequest()))
        #expect(result.providerError?.kind == .badReply)
    }

    // MARK: HTTP errors and retries

    @Test func anOverloadedVendorIsRetriedOnceBeforeAnyText() async throws {
        let sleeper = RecordingSleeper()
        let wire = ScriptedWire([
            .json(529, #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#),
            .sse(try anthropicText("completed")),
        ])
        let result = await Collected.of(anthropicPlanner(wire, sleeper: sleeper).stream(planRequest()))
        #expect(result.finished)
        #expect(wire.requests.count == 2)
        #expect(sleeper.recorded == [0.5])
    }

    @Test func anOverloadedEventBeforeTextIsRetriedOnceAtMost() async throws {
        let wire = ScriptedWire([
            .sse(try anthropicText("overloaded")), .sse(try anthropicText("overloaded")), .sse(try anthropicText("completed")),
        ])
        let result = await Collected.of(anthropicPlanner(wire).stream(planRequest()))
        #expect(result.providerError?.kind == .overloaded)
        #expect(wire.requests.count == 2)
    }

    @Test func anErrorEventAfterTextIsNotRetried() async throws {
        let wire = ScriptedWire([.sse(try anthropicText("error-midstream")), .sse(try anthropicText("completed"))])
        let result = await Collected.of(anthropicPlanner(wire).stream(planRequest()))
        #expect(result.text == "click 5 5\n")
        #expect(result.providerError?.kind == .overloaded)
        #expect(wire.requests.count == 1)
    }

    @Test(arguments: [
        (ScriptedWire.Reply.json(401, #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#), "unauthorized"),
        (.json(403, #"{"type":"error","error":{"type":"permission_error","message":"Your API key does not have permission"}}"#), "forbidden"),
        (.json(404, #"{"type":"error","error":{"type":"not_found_error","message":"model: claude-x"}}"#), "model_unavailable"),
        (.json(400, #"{"type":"error","error":{"type":"invalid_request_error","message":"Your credit balance is too low to access the Anthropic API."}}"#), "quota_exceeded"),
        (.json(402, #"{"type":"error","error":{"type":"billing_error","message":"billing"}}"#), "quota_exceeded"),
        (.json(413, #"{"type":"error","error":{"type":"request_too_large","message":"Request exceeds the maximum allowed number of bytes."}}"#), "unsupported"),
        (.json(400, #"{"type":"error","error":{"type":"invalid_request_error","message":"messages.0.content.1: text content blocks must be non-empty"}}"#), "unsupported"),
    ])
    func errorsARetryCannotFixAreClassifiedAndNotRetried(_ reply: ScriptedWire.Reply, _ kind: String) async throws {
        let wire = ScriptedWire([reply, .sse(try anthropicText("completed")), .sse(try anthropicText("completed"))])
        let result = await Collected.of(anthropicPlanner(wire).stream(planRequest()))
        #expect(result.providerError?.kindCode == kind)
        #expect(wire.requests.count == 1)
    }

    @Test func aShortRateLimitWaitsTheVendorsTimeALongOneIsNotRetried() async throws {
        let sleeper = RecordingSleeper()
        let limited = #"{"type":"error","error":{"type":"rate_limit_error","message":"Number of requests has exceeded your rate limit"}}"#
        let short = ScriptedWire([.json(429, limited, headers: ["retry-after": "2"]), .sse(try anthropicText("completed"))])
        #expect(await Collected.of(anthropicPlanner(short, sleeper: sleeper).stream(planRequest())).finished)
        #expect(sleeper.recorded == [2])

        let long = ScriptedWire([.json(429, limited, headers: ["retry-after": "60"]), .sse(try anthropicText("completed"))])
        let result = await Collected.of(anthropicPlanner(long).stream(planRequest()))
        #expect(result.providerError?.kind == .rateLimited(retryAfter: 60))
        #expect(long.requests.count == 1)
    }

    // MARK: refused optional fields

    @Test func aModelThatRefusesAnOptionalFieldIsAskedOnceMoreWithoutThemAndRemembered() async throws {
        let saved = Mutex<[Set<String>]>([])
        let memory = AnthropicFieldMemory(onChange: { set in saved.withLock { $0.append(set) } })
        let refusal = #"{"type":"error","error":{"type":"invalid_request_error","message":"output_config.effort: Input should be 'high'"}}"#
        let wire = ScriptedWire([.json(400, refusal), .sse(try anthropicText("completed")), .sse(try anthropicText("completed"))])
        let first = await Collected.of(anthropicPlanner(wire, memory: memory).stream(planRequest()))
        #expect(first.finished)
        #expect(wire.requests.count == 2)
        #expect(try wire.body(0)["output_config"] != nil)
        let plain = try wire.body(1)
        #expect(plain["output_config"] == nil)
        #expect(plain["fallbacks"] == nil)
        #expect(wire.requests[1].urlRequest.value(forHTTPHeaderField: "anthropic-beta") == nil)
        #expect(plain["system"] != nil, "only the optional fields go")

        let key = AnthropicFieldMemory.key(vendor: vendor("anthropic"), model: "claude-opus-5-5")
        #expect(memory.refusesOptionalFields(key))
        #expect(saved.withLock { $0 } == [[key]])

        // The next request leaves them out from the start.
        let second = await Collected.of(anthropicPlanner(wire, memory: memory).stream(planRequest()))
        #expect(second.finished)
        #expect(wire.requests.count == 3)
        #expect(try wire.body(2)["output_config"] == nil)

        memory.forgetAll()
        #expect(!memory.refusesOptionalFields(key))
        #expect(saved.withLock { $0.last } == [])
    }

    @Test func aRefusedBetaHeaderAlsoDropsTheOptionalFields() async throws {
        let refusal = #"{"type":"error","error":{"type":"invalid_request_error","message":"Unexpected value(s) `server-side-fallback-2026-07-01` for the `anthropic-beta` header."}}"#
        let wire = ScriptedWire([.json(400, refusal), .sse(try anthropicText("completed"))])
        let result = await Collected.of(anthropicPlanner(wire).stream(planRequest()))
        #expect(result.finished)
        #expect(wire.requests.count == 2)
        #expect(wire.requests[1].urlRequest.value(forHTTPHeaderField: "anthropic-beta") == nil)
    }

    @Test func aRequestWithoutOptionalFieldsIsNotSentAgainOnA400() async throws {
        let v = vendor("anthropic")
        var options = AnthropicOptions.apiKey(vendor: v, model: "claude-haiku-4-5")
        #expect(!options.hasOptionalFields)
        options.retry = .standard
        let refusal = #"{"type":"error","error":{"type":"invalid_request_error","message":"thinking: not supported"}}"#
        let wire = ScriptedWire([.json(400, refusal), .sse(try anthropicText("completed"))])
        let planner = AnthropicPlanner(info: claudeModel, vendor: v, transport: agreedTransport(v, wire: wire), options: options)
        let result = await Collected.of(planner.stream(planRequest()))
        #expect(result.providerError?.kind == .unsupported(param: nil))
        #expect(wire.requests.count == 1)
    }

    // MARK: cancelling, consent and keys

    @Test func cancellingTheConsumerClosesTheConnection() async throws {
        let wire = HangingWire(first: Data(#"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"click 1 1\n"}}"#.utf8 + Data("\n\n".utf8)))
        let planner = anthropicPlanner(wire)
        let reader = Task {
            var text = ""
            for try await event in planner.stream(planRequest()) {
                if case .text(let t) = event { text += t }
            }
            return text
        }
        try await wire.waitUntilOpen()
        reader.cancel()
        _ = try? await reader.value
        #expect(await wire.waitUntilClosed())
    }

    @Test func withoutConsentNothingIsSentAndTheTaskStops() async {
        let wire = ScriptedWire([.sse("data: {}\n\n")])
        let v = vendor("anthropic")
        let transport = ProviderTransport(consents: settingsConsents(), credentials: FakeCredentials(["anthropic": "sk-ant-x"]), wire: wire)
        let planner = AnthropicPlanner(info: claudeModel, vendor: v, transport: transport, options: .apiKey(vendor: v, model: "claude-opus-5-5"))
        let result = await Collected.of(planner.stream(planRequest()))
        #expect(result.error is TransportRefusal)
        #expect((result.error as? any PlannerFailureReporting)?.plannerFailure == .fatal)
        #expect(wire.requests.isEmpty)
    }

    @Test func anEchoedKeyReachesNeitherTheErrorNorTheLog() async throws {
        let key = "sk-ant-api03-Zx9Yw8Vu7Ts6Rq5Po4Nm3Lk2Ji1Hg0FeDcBa98-AAAA"
        let sink = MemoryLogSink()
        let log = AppLog(sink: sink)
        let wire = ScriptedWire([
            .json(401, "{\"type\":\"error\",\"error\":{\"type\":\"authentication_error\",\"message\":\"invalid x-api-key \(key)\"}}",
                headers: ["request-id": "req_77"])
        ])
        let v = vendor("anthropic")
        let planner = AnthropicPlanner(
            info: claudeModel, vendor: v, transport: agreedTransport(v, wire: wire, key: key, log: log),
            options: .apiKey(vendor: v, model: "claude-opus-5-5"), log: log)
        let result = await Collected.of(planner.stream(planRequest()))
        let error = try #require(result.providerError)
        #expect(error.kind == .unauthorized)
        #expect(error.requestID == "req_77")
        #expect(!error.description.contains(key))
        #expect(!String(describing: result.error as Any).contains(key))
        #expect(sink.lines.contains("provider_error"))
        #expect(!sink.lines.contains(key))
        #expect(!sink.lines.contains("Zx9Yw8"))
    }

    // MARK: helpers

    var noRetry: AnthropicOptions {
        var o = AnthropicOptions.apiKey(vendor: vendor("anthropic"), model: claudeModel.model)
        o.retry = .never
        return o
    }

    func decoded(_ data: Data) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}

let claudeModel = ModelInfo(
    vendor: "anthropic", model: "claude-opus-5-5", displayName: "Claude Opus 5.5", seesImages: true, coordinates: .pixels)

/// An Anthropic planner over `wire` with Anthropic's vendor entry.
func anthropicPlanner(
    _ wire: any NetworkWire, options: AnthropicOptions? = nil, sleeper: RecordingSleeper = RecordingSleeper(),
    memory: AnthropicFieldMemory = AnthropicFieldMemory(), log: AppLog? = nil
) -> AnthropicPlanner {
    let v = vendor("anthropic")
    return AnthropicPlanner(
        info: claudeModel, vendor: v, transport: agreedTransport(v, wire: wire, log: log),
        options: options ?? .apiKey(vendor: v, model: claudeModel.model), memory: memory, log: log,
        sleep: sleeper.sleep)
}

/// A sample from `fixtures/anthropic`.
func anthropicSample(_ name: String) throws -> Data {
    try Fixtures.data("anthropic/\(name).sse", in: Bundle.module)
}

func anthropicText(_ name: String) throws -> String {
    String(decoding: try anthropicSample(name), as: UTF8.self)
}

/// A network whose reply sends one piece and then never ends; records when
/// the body is closed (the consumer went away).
final class HangingWire: NetworkWire {
    private let first: Data
    private let state = Mutex((opened: false, closed: false))

    init(first: Data) { self.first = first }

    func open(_ request: ClearedRequest) async throws -> WireResponse {
        state.withLock { $0.opened = true }
        let piece = first
        let body = AsyncThrowingStream<Data, any Error> { c in
            c.yield(piece)
            c.onTermination = { [weak self] _ in self?.state.withLock { $0.closed = true } }
        }
        return WireResponse(status: 200, headers: ["content-type": "text/event-stream"], body: body)
    }

    /// Polls briefly (at most two seconds) for the request to be opened.
    func waitUntilOpen() async throws {
        for _ in 0..<200 where !state.withLock({ $0.opened }) { try await Task.sleep(for: .milliseconds(10)) }
    }

    /// Polls briefly (at most two seconds) for the body to be closed.
    func waitUntilClosed() async -> Bool {
        for _ in 0..<200 {
            if state.withLock({ $0.closed }) { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }
}
