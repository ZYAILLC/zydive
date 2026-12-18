import AppCore
import Foundation
import Testing
import TestSupport

@testable import Providers

/// A chat completions sample stream or error body from `fixtures/compatible`.
func compatibleSample(_ name: String) throws -> Data {
    try Fixtures.data("compatible/\(name)", in: Bundle.module)
}

func compatibleSSE(_ name: String) throws -> ScriptedWire.Reply {
    .sse(String(decoding: try compatibleSample("\(name).sse"), as: UTF8.self))
}

func compatibleError(_ status: Int, _ name: String, headers: [String: String] = [:]) throws -> ScriptedWire.Reply {
    .json(status, String(decoding: try compatibleSample("\(name).json"), as: UTF8.self), headers: headers)
}

/// A chat completions planner over `wire` with a bundled vendor entry.
func compatiblePlanner(
    _ wire: any NetworkWire, vendor id: String = "mistral", model: String = "mistral-large-4-0",
    options: ChatCompletionsOptions? = nil, memory: (any RefusedFieldMemory)? = nil,
    sleeper: RecordingSleeper = RecordingSleeper(), log: AppLog? = nil
) -> ChatCompletionsPlanner {
    let v = vendor(id)
    let info = ModelInfo(vendor: id, model: model, displayName: model, seesImages: true, coordinates: .pixels)
    return ChatCompletionsPlanner(
        info: info, vendor: v, transport: agreedTransport(v, wire: wire, log: log),
        options: options ?? .forVendor(v, model: model),
        memory: memory ?? StoredRefusedFields(backend: MemorySettingsBackend()), log: log, sleep: sleeper.sleep)
}

/// The chat completions planner: what it sends to each vendor, what it makes
/// of the sample streams (cut anywhere), errors, retries, and dropping a
/// refused optional field. No network: a scripted wire.
@Suite struct ChatCompletionsPlannerTests {
    // MARK: the request

    @Test func sendsASystemMessageThenOneUserMessageWithTheImageThenTheText() async throws {
        let wire = ScriptedWire([try compatibleSSE("completed")])
        let result = await Collected.of(compatiblePlanner(wire).stream(planRequest()))
        #expect(result.finished)
        let request = try #require(wire.requests.first).urlRequest
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://api.mistral.ai/v1/chat/completions")
        #expect(request.value(forHTTPHeaderField: "Accept") == "text/event-stream")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test-planner-0000000000000000")

        let body = try wire.body()
        #expect(body["model"] as? String == "mistral-large-4-0")
        #expect(body["stream"] as? Bool == true)
        #expect((body["stream_options"] as? [String: Any])?["include_usage"] as? Bool == true)
        #expect(body["max_tokens"] as? Int == 2048)
        #expect(body["temperature"] as? Double == 0.2)
        #expect(body["reasoning_effort"] as? String == "low")
        #expect(body["tools"] == nil)
        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(messages.map { $0["role"] as? String } == ["system", "user"])
        #expect(messages[0]["content"] as? String == "You operate a Mac. Reply with command lines.")
        let content = try #require(messages[1]["content"] as? [[String: Any]])
        #expect(content.map { $0["type"] as? String } == ["image_url", "text"])
        let expectedImage = "data:image/jpeg;base64," + FakeScreen.placeholderBytes(seq: 7).base64EncodedString()
        #expect((content[0]["image_url"] as? [String: Any])?["url"] as? String == expectedImage)
        #expect(content[1]["text"] as? String == "Task: open the file menu.")
    }

    /// Each vendor's lowest thinking setting, as its entry describes it, at its address.
    @Test(arguments: [
        ("openrouter", "qwen/qwen3-vl-plus", "https://openrouter.ai/api/v1/chat/completions",
            #"{"reasoning":{"effort":"none"}}"#),
        ("qwen-cn", "qwen3.7-plus", "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions",
            #"{"enable_thinking":false}"#),
        ("qwen-intl", "qwen3.7-plus", "https://dashscope-intl.aliyuncs.com/compatible-mode/v1/chat/completions",
            #"{"enable_thinking":false}"#),
        ("doubao", "doubao-seed-2-2-turbo-261215", "https://ark.cn-beijing.volces.com/api/v3/chat/completions",
            #"{"thinking":{"type":"disabled"}}"#),
        ("deepseek", "deepseek-flash", "https://api.deepseek.com/chat/completions", #"{"thinking":{"type":"disabled"}}"#),
        ("zhipu-cn", "glm-5.4", "https://open.bigmodel.cn/api/paas/v4/chat/completions", #"{"reasoning_effort":"low"}"#),
        ("kimi-intl", "kimi-k3", "https://api.moonshot.ai/v1/chat/completions", #"{"reasoning_effort":"low"}"#),
        ("minimax-intl", "MiniMax-M4", "https://api.minimax.io/v1/chat/completions", #"{"reasoning_effort":"low"}"#),
        ("ollama", "qwen3-vl:8b", "http://localhost:11434/v1/chat/completions",
            #"{"reasoning_effort":"none","think":false}"#),
        ("lmstudio", "local-vlm", "http://localhost:1234/v1/chat/completions", "{}"),
    ])
    func eachVendorGetsItsThinkingFieldsAtItsAddress(_ id: String, _ model: String, _ url: String, _ thinking: String)
        async throws
    {
        let wire = ScriptedWire([try compatibleSSE("completed")])
        let result = await Collected.of(compatiblePlanner(wire, vendor: id, model: model).stream(planRequest()))
        #expect(result.finished)
        #expect(wire.requests.first?.urlRequest.url?.absoluteString == url)
        let body = try wire.body()
        let expected = try #require(try JSONSerialization.jsonObject(with: Data(thinking.utf8)) as? [String: Any])
        for (name, value) in expected {
            #expect(body[name] as? NSObject == value as? NSObject, "\(id) \(name)")
        }
        let standard: Set<String> = ["model", "messages", "stream", "stream_options", "max_tokens", "temperature"]
        #expect(Set(body.keys).subtracting(standard) == Set(expected.keys), "\(id) sends no other fields")
    }

    @Test func withoutAFrameTheContextGoesAsPlainTextAndScreenshotsAreNotDeclared() async throws {
        let consents = settingsConsents()
        let v = vendor("deepseek")
        agree(consents, v, ConsentCategory.task.subtracting([.screenshots]))
        let wire = ScriptedWire([try compatibleSSE("completed")])
        let transport = ProviderTransport(consents: consents, credentials: FakeCredentials(["deepseek": "sk-test-x"]), wire: wire)
        let planner = ChatCompletionsPlanner(
            info: testModel, vendor: v, transport: transport, options: .forVendor(v, model: "deepseek-flash"),
            memory: StoredRefusedFields(backend: MemorySettingsBackend()))
        let result = await Collected.of(planner.stream(planRequest(frame: false)))
        #expect(result.finished)
        let messages = try #require(try wire.body()["messages"] as? [[String: Any]])
        #expect(messages[1]["content"] as? String == "Task: open the file menu.")
        // With a frame the same consent is not enough: nothing goes out.
        let again = await Collected.of(planner.stream(planRequest(frame: true)))
        #expect(again.error is TransportRefusal)
        #expect(wire.requests.count == 1)
    }

    @Test func aVendorWhoseBase64GoesWithoutThePrefixGetsTheBareBase64() throws {
        var v = vendor("zhipu-cn")
        #expect(ChatCompletionsOptions.forVendor(v, model: "glm-5.4").imageEncoding == .dataURI, "unknown: data URI")
        v.limits.dataURIPrefix = false
        let options = ChatCompletionsOptions.forVendor(v, model: "glm-5.4")
        #expect(options.imageEncoding == .bareBase64)
        let body = ChatCompletionsPlanner.body(for: planRequest(), model: "glm-5.4", options: options)
        let content = try #require((body["messages"] as? [[String: Any]])?.last?["content"] as? [[String: Any]])
        let url = try #require((content[0]["image_url"] as? [String: Any])?["url"] as? String)
        #expect(url == FakeScreen.placeholderBytes(seq: 7).base64EncodedString())
    }

    @Test func extraFieldsNeverReplaceTheRequiredOnes() throws {
        var options = ChatCompletionsOptions.forVendor(vendor("ollama"), model: "m")
        options.extraFields["model"] = .string("other")
        options.extraFields["stream"] = .bool(false)
        options.extraFields["messages"] = .array([])
        let body = ChatCompletionsPlanner.body(for: planRequest(), model: "m", options: options, omitting: ["model", "stream", "messages"])
        #expect(body["model"] as? String == "m")
        #expect(body["stream"] as? Bool == true)
        #expect((body["messages"] as? [Any])?.count == 2)
        #expect(body["think"] as? Bool == false)
    }

    // MARK: recorded samples

    @Test func aCompletedSampleGivesItsTextAndUsage() async throws {
        let wire = ScriptedWire([try compatibleSSE("completed")])
        let result = await Collected.of(compatiblePlanner(wire).stream(planRequest()))
        #expect(result.error == nil)
        #expect(result.finished)
        #expect(result.text == "click 412 230\ntype \"你好，世界\"\nsay 已完成 ✅\ndone")
        #expect(result.pieces.count == 7)
        #expect(result.usage == [TokenUsage(input: 1543, output: 21, cachedInput: 1024)])
    }

    @Test func aCRLFSampleWithCommentsReasoningAndAMultiLineEventCompletes() async throws {
        let wire = ScriptedWire([try compatibleSSE("crlf-reasoning")])
        let result = await Collected.of(compatiblePlanner(wire, vendor: "openrouter").stream(planRequest()))
        #expect(result.error == nil)
        #expect(result.finished)
        #expect(result.text == "scroll down 3\ndone", "reasoning text is not part of the reply")
        #expect(result.usage == [TokenUsage(input: 900, output: 12, cachedInput: 512)])
    }

    @Test func usageRepeatedInEveryChunkCountsOnceAndOtherChoicesAreIgnored() async throws {
        let wire = ScriptedWire([try compatibleSSE("usage-in-choice")])
        let result = await Collected.of(compatiblePlanner(wire, vendor: "kimi-cn", model: "kimi-k3").stream(planRequest()))
        #expect(result.finished)
        #expect(result.text == "press cmd+s\ndone")
        #expect(result.usage == [TokenUsage(input: 800, output: 6)])
    }

    @Test(arguments: [
        "completed", "crlf-reasoning", "usage-in-choice", "truncated", "stop-without-done", "length", "midstream-error",
        "content-filter", "refusal",
    ])
    func samplesCutAtRandomGiveTheSameResult(_ name: String) async throws {
        let data = try compatibleSample("\(name).sse")
        let whole = await Collected.of(compatiblePlanner(ScriptedWire([.sse(data, cuts: [])]), options: noRetry).stream(planRequest()))
        var random = SplitMix(state: UInt64(name.utf8.count) &* 104_729)
        for _ in 0..<60 {
            let cuts = (0..<Int.random(in: 1...40, using: &random)).map { _ in Int.random(in: 1..<data.count, using: &random) }
            let wire = ScriptedWire([.sse(data, cuts: cuts)])
            let result = await Collected.of(compatiblePlanner(wire, options: noRetry).stream(planRequest()))
            #expect(result.text == whole.text, "cuts \(cuts.sorted())")
            #expect(result.finished == whole.finished)
            #expect(result.usage == whole.usage)
            #expect(result.providerError?.kind == whole.providerError?.kind)
        }
    }

    var noRetry: ChatCompletionsOptions {
        var o = ChatCompletionsOptions.forVendor(vendor("mistral"), model: "mistral-large-4-0")
        o.retry = .never
        return o
    }

    @Test func aStreamInterruptedMidLineIsTruncatedAndNotRetriedAfterText() async throws {
        let wire = ScriptedWire([try compatibleSSE("truncated"), try compatibleSSE("completed")])
        let result = await Collected.of(compatiblePlanner(wire).stream(planRequest()))
        // The last event was cut off before its blank line: never dispatched.
        #expect(result.text == "click 10 20\n")
        #expect(!result.finished)
        #expect(result.providerError?.kind == .truncated)
        #expect(wire.requests.count == 1, "text had arrived: no retry")
    }

    @Test func aStopWithoutTheDoneMarkerIsNotASuccess() async throws {
        let wire = ScriptedWire([try compatibleSSE("stop-without-done")])
        let result = await Collected.of(compatiblePlanner(wire).stream(planRequest()))
        #expect(result.text == "done")
        #expect(!result.finished)
        #expect(result.providerError?.kind == .truncated)
    }

    @Test func aDroppedConnectionAfterTextIsAnErrorNotASuccess() async throws {
        let first = #"data: {"choices":[{"index":0,"delta":{"content":"click 1 1\n"}}]}"# + "\n\n"
        let wire = ScriptedWire([
            .response(status: 200, pieces: [Data(first.utf8)], thenFail: URLError(.networkConnectionLost)),
            try compatibleSSE("completed"),
        ])
        let result = await Collected.of(compatiblePlanner(wire).stream(planRequest()))
        #expect(result.text == "click 1 1\n")
        #expect(!result.finished)
        #expect(result.providerError?.kind == .network)
        #expect(wire.requests.count == 1)
    }

    @Test(arguments: [
        ("length", ProviderError.Kind.truncated, "length"),
        ("midstream-error", .overloaded, "502"),
        ("content-filter", .refused, "sensitive"),
        ("refusal", .refused, "refusal"),
    ])
    func errorSamplesBecomeTheirKinds(_ name: String, _ kind: ProviderError.Kind, _ code: String) async throws {
        let wire = ScriptedWire([
            .sse(String(decoding: try compatibleSample("\(name).sse"), as: UTF8.self), headers: ["x-request-id": "req_c0ffee"])
        ])
        let result = await Collected.of(compatiblePlanner(wire, options: noRetry).stream(planRequest()))
        #expect(!result.finished)
        #expect(result.providerError?.kind == kind)
        #expect(result.providerError?.code == code)
        #expect(result.providerError?.requestID == "req_c0ffee")
    }

    @Test func aMidStreamErrorKeepsTheTextAndIsNotRetried() async throws {
        let wire = ScriptedWire([try compatibleSSE("midstream-error"), try compatibleSSE("completed")])
        let result = await Collected.of(compatiblePlanner(wire, vendor: "openrouter").stream(planRequest()))
        #expect(result.text == "click 300 200\n")
        #expect(result.providerError?.kind == .overloaded)
        #expect(wire.requests.count == 1)
    }

    @Test func aRefusalKeepsNoneOfTheModelsWords() async throws {
        let wire = ScriptedWire([try compatibleSSE("refusal")])
        let result = await Collected.of(compatiblePlanner(wire).stream(planRequest()))
        #expect(result.text.isEmpty)
        #expect(!String(describing: result.error as Any).contains("help"))
    }

    @Test func aReplyThatIsNotAnEventStreamIsABadReply() async {
        let wire = ScriptedWire([.response(status: 200, headers: ["content-type": "text/html"], pieces: [Data("<html>login</html>".utf8)])])
        let result = await Collected.of(compatiblePlanner(wire, options: noRetry).stream(planRequest()))
        #expect(result.providerError?.kind == .badReply)
    }

    @Test func anEventThatIsNotJSONIsABadReply() async {
        let wire = ScriptedWire([.sse("data: {not json\n\n")])
        let result = await Collected.of(compatiblePlanner(wire, options: noRetry).stream(planRequest()))
        #expect(result.providerError?.kind == .badReply)
    }

    // MARK: errors and retries

    @Test(arguments: [
        (401, "error-401", ProviderError.Kind.unauthorized),
        (402, "error-402-balance", .quotaExceeded),
    ])
    func errorBodiesAreClassifiedAndNotRetried(_ status: Int, _ name: String, _ kind: ProviderError.Kind) async throws {
        let wire = ScriptedWire([try compatibleError(status, name, headers: ["x-request-id": "req_1"]), try compatibleSSE("completed")])
        let result = await Collected.of(compatiblePlanner(wire, vendor: "deepseek", model: "deepseek-flash").stream(planRequest()))
        #expect(result.providerError?.kind == kind)
        #expect(result.providerError?.status == status)
        #expect(result.providerError?.requestID == "req_1")
        #expect(wire.requests.count == 1)
    }

    @Test func aRouterErrorBeforeAnyTextIsRetriedOnce() async throws {
        let sleeper = RecordingSleeper()
        let wire = ScriptedWire([try compatibleSSE("error-before-text"), try compatibleSSE("completed")])
        let result = await Collected.of(compatiblePlanner(wire, vendor: "openrouter", sleeper: sleeper).stream(planRequest()))
        #expect(result.finished)
        #expect(wire.requests.count == 2)
        #expect(sleeper.recorded == [0.5])
    }

    @Test func anOverloadedVendorIsRetriedAtMostOnce() async throws {
        let wire = ScriptedWire([
            .json(503, #"{"error":{"message":"busy"}}"#), .json(503, #"{"error":{"message":"busy"}}"#),
            try compatibleSSE("completed"),
        ])
        let result = await Collected.of(compatiblePlanner(wire).stream(planRequest()))
        #expect(result.providerError?.kind == .overloaded)
        #expect(wire.requests.count == 2)
    }

    @Test func withoutConsentNothingIsSent() async {
        let wire = ScriptedWire([.sse("data: [DONE]\n\n")])
        let v = vendor("qwen-cn")
        let transport = ProviderTransport(consents: settingsConsents(), credentials: FakeCredentials(["qwen-cn": "sk-x"]), wire: wire)
        let planner = ChatCompletionsPlanner(
            info: testModel, vendor: v, transport: transport, options: .forVendor(v, model: "m"),
            memory: StoredRefusedFields(backend: MemorySettingsBackend()))
        let result = await Collected.of(planner.stream(planRequest()))
        #expect(result.error is TransportRefusal)
        #expect(wire.requests.isEmpty)
    }

    @Test func anEchoedKeyReachesNeitherTheErrorNorTheLog() async throws {
        let key = "sk-or-v1-Zx9Yw8Vu7Ts6Rq5Po4Nm3Lk2Ji1Hg0FeDcBa98"
        let sink = MemoryLogSink()
        let log = AppLog(sink: sink)
        let wire = ScriptedWire([
            .json(401, "{\"error\":{\"code\":401,\"message\":\"No auth credentials found for \(key)\"}}")
        ])
        let v = vendor("openrouter")
        let planner = ChatCompletionsPlanner(
            info: testModel, vendor: v, transport: agreedTransport(v, wire: wire, key: key, log: log),
            options: .forVendor(v, model: "m"), memory: StoredRefusedFields(backend: MemorySettingsBackend()), log: log)
        let result = await Collected.of(planner.stream(planRequest()))
        let error = try #require(result.providerError)
        #expect(error.kind == .unauthorized)
        #expect(!error.description.contains(key))
        #expect(!sink.lines.contains(key))
        #expect(!sink.lines.contains("Zx9Yw8"))
        #expect(sink.lines.contains("provider_error"))
    }
}
