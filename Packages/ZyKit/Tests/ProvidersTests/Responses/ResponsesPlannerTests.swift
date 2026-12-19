import AppCore
import Foundation
import Testing
import TestSupport

@testable import Providers

/// The Responses planner: what it sends, and what it makes of the sample
/// streams (cut anywhere), errors and retries. No network: a scripted wire.
@Suite struct ResponsesPlannerTests {
    // MARK: the request

    @Test func sendsInstructionsAndOneUserMessageWithTextThenImage() async throws {
        let wire = ScriptedWire([.sse(String(decoding: try responsesSample("completed"), as: UTF8.self))])
        _ = await Collected.of(responsesPlanner(wire).stream(planRequest()))
        let request = try #require(wire.requests.first).urlRequest
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://api.openai.com/v1/responses")
        #expect(request.value(forHTTPHeaderField: "Accept") == "text/event-stream")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test-planner-0000000000000000")

        let body = try wire.body()
        #expect(body["model"] as? String == "gpt-test")
        #expect(body["instructions"] as? String == "You operate a Mac. Reply with command lines.")
        #expect(body["stream"] as? Bool == true)
        #expect(body["store"] as? Bool == false)
        #expect(body["max_output_tokens"] as? Int == 2048)
        let input = try #require(body["input"] as? [[String: Any]])
        #expect(input.count == 1)
        #expect(input[0]["role"] as? String == "user")
        let content = try #require(input[0]["content"] as? [[String: Any]])
        #expect(content.map { $0["type"] as? String } == ["input_text", "input_image"])
        #expect(content[0]["text"] as? String == "Task: open the file menu.")
        let expectedImage = "data:image/jpeg;base64," + FakeScreen.placeholderBytes(seq: 7).base64EncodedString()
        #expect(content[1]["image_url"] as? String == expectedImage)
        #expect(content[1]["detail"] == nil)
        // The frame's detail is sent only when set.
        var detailed = ResponsesOptions.chatGPTPlan()
        detailed.imageDetail = "original"
        let data = try ResponsesPlanner.body(for: planRequest(), model: "gpt-test", options: detailed)
        let again = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let parts = try #require((again["input"] as? [[String: Any]])?.first?["content"] as? [[String: Any]])
        #expect(parts[1]["detail"] as? String == "original")
        #expect(body["tools"] == nil)
        #expect(!input.contains { $0["role"] as? String == "system" })
    }

    @Test func withoutAFrameSendsTextOnlyAndDoesNotDeclareScreenshots() async throws {
        let consents = settingsConsents()
        let v = vendor("openai")
        // Agreed to everything except screenshots.
        agree(consents, v, ConsentCategory.task.subtracting([.screenshots]))
        let wire = ScriptedWire([.sse(String(decoding: try responsesSample("completed"), as: UTF8.self))])
        let transport = ProviderTransport(consents: consents, credentials: FakeCredentials(["openai": "sk-test-x"]), wire: wire)
        let planner = ResponsesPlanner(info: testModel, vendor: v, transport: transport, options: .apiKey(vendor: v, model: "m"))
        let result = await Collected.of(planner.stream(planRequest(frame: false)))
        #expect(result.finished)
        let content = try #require((try wire.body()["input"] as? [[String: Any]])?.first?["content"] as? [[String: Any]])
        #expect(content.map { $0["type"] as? String } == ["input_text"])
        // With a frame the same consent is not enough: nothing goes out.
        let again = await Collected.of(planner.stream(planRequest(frame: true)))
        #expect(again.error is TransportRefusal)
        #expect(wire.requests.count == 1)
    }

    @Test func theVendorsLowestThinkingSettingGoesIntoTheBody() async throws {
        let wire = ScriptedWire([.sse(String(decoding: try responsesSample("completed"), as: UTF8.self))])
        let v = vendor("xai")
        let planner = ResponsesPlanner(
            info: testModel, vendor: v, transport: agreedTransport(v, wire: wire),
            options: .apiKey(vendor: v, model: "grok-4.7"))
        _ = await Collected.of(planner.stream(planRequest()))
        let body = try wire.body()
        #expect((body["reasoning"] as? [String: Any])?["effort"] as? String == "low")
        #expect(wire.requests.first?.urlRequest.url?.absoluteString == "https://api.grok.com/v1/responses")
    }

    @Test func theChatGPTPlanRouteLeavesOutTheFieldsItRefuses() throws {
        var options = ResponsesOptions.chatGPTPlan(extraFields: [
            "temperature": .number(0.2), "max_output_tokens": .number(10), "metadata": .object([:]),
            "reasoning": .object(["effort": .string("low")]), "model": .string("other"), "store": .bool(true),
        ])
        options.maxOutputTokens = 500
        let data = try ResponsesPlanner.body(for: planRequest(), model: "gpt-test", options: options)
        let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        for refused in ResponsesOptions.refusedOnChatGPTPlan { #expect(body[refused] == nil, "\(refused)") }
        #expect(body["model"] as? String == "gpt-test")
        #expect(body["store"] as? Bool == false)
        #expect(body["stream"] as? Bool == true)
        #expect((body["reasoning"] as? [String: Any])?["effort"] as? String == "low")
        #expect(options.retry == .never)
    }

    // MARK: recorded samples

    @Test func aCompletedSampleGivesItsTextAndUsage() async throws {
        let wire = ScriptedWire([.sse(String(decoding: try responsesSample("completed"), as: UTF8.self))])
        let result = await Collected.of(responsesPlanner(wire).stream(planRequest()))
        #expect(result.error == nil)
        #expect(result.finished)
        #expect(result.text == "click 412 230\ntype \"你好，世界\"\nsay 已完成 ✅\ndone")
        #expect(result.pieces.count == 7)
        #expect(result.usage == [TokenUsage(input: 1543, output: 21, cachedInput: 1024)])
    }

    @Test func aCRLFSampleWithCommentsAndAMultiLineEventCompletes() async throws {
        let wire = ScriptedWire([.sse(String(decoding: try responsesSample("crlf-keepalive"), as: UTF8.self))])
        let result = await Collected.of(responsesPlanner(wire).stream(planRequest()))
        #expect(result.error == nil)
        #expect(result.finished)
        #expect(result.text == "scroll down 3\ndone")
        #expect(result.usage == [TokenUsage(input: 900, output: 12)])
    }

    @Test(arguments: ["completed", "crlf-keepalive", "truncated", "incomplete", "usage-limit-midstream", "refusal"])
    func samplesCutAtRandomGiveTheSameResult(_ name: String) async throws {
        let data = try responsesSample(name)
        let whole = await Collected.of(responsesPlanner(ScriptedWire([.sse(data, cuts: [])])).stream(planRequest()))
        var random = SplitMix(state: UInt64(name.utf8.count) &* 7919)
        for _ in 0..<60 {
            let cuts = (0..<Int.random(in: 1...40, using: &random)).map { _ in Int.random(in: 1..<data.count, using: &random) }
            let wire = ScriptedWire([.sse(data, cuts: cuts)])
            let result = await Collected.of(responsesPlanner(wire, options: noRetry).stream(planRequest()))
            #expect(result.text == whole.text, "cuts \(cuts.sorted())")
            #expect(result.finished == whole.finished)
            #expect(result.usage == whole.usage)
            #expect(result.providerError?.kind == whole.providerError?.kind)
        }
    }

    var noRetry: ResponsesOptions {
        var o = ResponsesOptions.apiKey(vendor: vendor("openai"), model: "gpt-test")
        o.retry = .never
        return o
    }

    @Test func aStreamThatEndsWithoutTheCompletionEventIsTruncated() async throws {
        let wire = ScriptedWire([.sse(String(decoding: try responsesSample("truncated"), as: UTF8.self))])
        let result = await Collected.of(responsesPlanner(wire).stream(planRequest()))
        #expect(result.text == "click 10 20\n")
        #expect(!result.finished)
        #expect(result.providerError?.kind == .truncated)
        #expect(wire.requests.count == 1, "text had arrived: no retry")
    }

    @Test func aDroppedConnectionAfterTextIsAnErrorNotASuccess() async throws {
        let wire = ScriptedWire([
            .response(status: 200, pieces: [Data(#"data: {"type":"response.output_text.delta","delta":"click 1 1\n"}"#.utf8), Data("\n\n".utf8)], thenFail: URLError(.networkConnectionLost))
        ])
        let result = await Collected.of(responsesPlanner(wire).stream(planRequest()))
        #expect(result.text == "click 1 1\n")
        #expect(!result.finished)
        #expect(result.providerError?.kind == .network)
        #expect(wire.requests.count == 1)
    }

    @Test(arguments: [
        ("incomplete", ProviderError.Kind.truncated, "max_output_tokens"),
        ("server-error", .overloaded, "server_error"),
        ("usage-limit-midstream", .quotaExceeded, "subscription_sharing_usage_limit_exceeded"),
        ("error-rate-limit", .rateLimited(retryAfter: nil), "rate_limit_exceeded"),
        ("refusal", .refused, "refusal"),
    ])
    func errorSamplesBecomeTheirKinds(_ name: String, _ kind: ProviderError.Kind, _ code: String) async throws {
        let wire = ScriptedWire([.sse(String(decoding: try responsesSample(name), as: UTF8.self), headers: ["x-request-id": "req_abc123"])])
        let result = await Collected.of(responsesPlanner(wire, options: noRetry).stream(planRequest()))
        #expect(!result.finished)
        #expect(result.providerError?.kind == kind)
        #expect(result.providerError?.code == code)
        #expect(result.providerError?.requestID == "req_abc123")
    }

    @Test func aRefusalKeepsNoneOfTheModelsWords() async throws {
        let wire = ScriptedWire([.sse(String(decoding: try responsesSample("refusal"), as: UTF8.self))])
        let result = await Collected.of(responsesPlanner(wire).stream(planRequest()))
        #expect(result.text.isEmpty)
        let shown = result.providerError.map { String(describing: $0) } ?? ""
        #expect(!shown.contains("help"))
    }

    @Test func aReplyThatIsNotAnEventStreamIsABadReply() async {
        let wire = ScriptedWire([.response(status: 200, headers: ["content-type": "text/html"], pieces: [Data("<html>login</html>".utf8)])])
        let result = await Collected.of(responsesPlanner(wire, options: noRetry).stream(planRequest()))
        #expect(result.providerError?.kind == .badReply)
    }

    @Test func aJSONErrorWithStatus200IsClassifiedByItsCode() async {
        let wire = ScriptedWire([.json(200, #"{"error":{"code":"insufficient_quota","message":"quota"}}"#)])
        let result = await Collected.of(responsesPlanner(wire).stream(planRequest()))
        #expect(result.providerError?.kind == .quotaExceeded)
        #expect(wire.requests.count == 1)
    }

    @Test func anEventThatIsNotJSONIsABadReply() async {
        let wire = ScriptedWire([.sse("data: {not json\n\n")])
        let result = await Collected.of(responsesPlanner(wire, options: noRetry).stream(planRequest()))
        #expect(result.providerError?.kind == .badReply)
    }

    // MARK: retries

    @Test func retriesOnceBeforeAnyTextAndThenSucceeds() async throws {
        let sleeper = RecordingSleeper()
        let wire = ScriptedWire([
            .json(503, #"{"error":{"message":"overloaded"}}"#),
            .sse(String(decoding: try responsesSample("completed"), as: UTF8.self)),
        ])
        let result = await Collected.of(responsesPlanner(wire, sleeper: sleeper).stream(planRequest()))
        #expect(result.finished)
        #expect(result.text.hasSuffix("done"))
        #expect(wire.requests.count == 2)
        #expect(sleeper.recorded == [0.5])
    }

    @Test func retriesAtMostOnce() async {
        let wire = ScriptedWire([.fail(URLError(.timedOut)), .fail(URLError(.timedOut)), .fail(URLError(.timedOut))])
        let result = await Collected.of(responsesPlanner(wire).stream(planRequest()))
        #expect(result.providerError?.kind == .network)
        #expect(wire.requests.count == 2)
    }

    @Test func aStreamFailingBeforeTextIsRetriedButNotAfterText() async throws {
        let failedEarly = ScriptedWire([
            .sse(String(decoding: try responsesSample("server-error"), as: UTF8.self)),
            .sse(String(decoding: try responsesSample("completed"), as: UTF8.self)),
        ])
        let early = await Collected.of(responsesPlanner(failedEarly).stream(planRequest()))
        #expect(early.finished)
        #expect(failedEarly.requests.count == 2)

        let truncatedLate = ScriptedWire([
            .sse(String(decoding: try responsesSample("truncated"), as: UTF8.self)),
            .sse(String(decoding: try responsesSample("completed"), as: UTF8.self)),
        ])
        let late = await Collected.of(responsesPlanner(truncatedLate).stream(planRequest()))
        #expect(late.providerError?.kind == .truncated)
        #expect(truncatedLate.requests.count == 1)
    }

    @Test(arguments: [
        ScriptedWire.Reply.json(401, #"{"error":{"code":"invalid_api_key","message":"bad key"}}"#),
        .json(429, #"{"error":{"code":"insufficient_quota","message":"quota"}}"#),
        .json(404, #"{"error":{"code":"model_not_found","message":"no"}}"#),
        .json(400, #"{"error":{"code":"unsupported_parameter","param":"max_output_tokens","message":"no"}}"#),
        .json(403, #"{"error":{"code":"unsupported_country_region_territory","message":"no"}}"#),
    ])
    func errorsARetryCannotFixAreNotRetried(_ reply: ScriptedWire.Reply) async {
        let wire = ScriptedWire([reply, .sse("data: {\"type\":\"response.completed\"}\n\n")])
        let result = await Collected.of(responsesPlanner(wire).stream(planRequest()))
        #expect(result.error != nil)
        #expect(wire.requests.count == 1)
    }

    @Test func aShortRateLimitWaitsTheVendorsTimeALongOneIsNotRetried() async throws {
        let sleeper = RecordingSleeper()
        let short = ScriptedWire([
            .json(429, #"{"error":{"code":"rate_limit_exceeded","message":"slow"}}"#, headers: ["retry-after": "2"]),
            .sse(String(decoding: try responsesSample("completed"), as: UTF8.self)),
        ])
        #expect(await Collected.of(responsesPlanner(short, sleeper: sleeper).stream(planRequest())).finished)
        #expect(sleeper.recorded == [2])

        let long = ScriptedWire([
            .json(429, #"{"error":{"code":"rate_limit_exceeded","message":"slow"}}"#, headers: ["retry-after": "60"]),
            .sse(String(decoding: try responsesSample("completed"), as: UTF8.self)),
        ])
        let result = await Collected.of(responsesPlanner(long).stream(planRequest()))
        #expect(result.providerError?.kind == .rateLimited(retryAfter: 60))
        #expect(long.requests.count == 1)
    }

    @Test func theChatGPTPlanRouteNeverRetries() async throws {
        let wire = ScriptedWire([
            .json(503, #"{"error":{"message":"overloaded"}}"#),
            .sse(String(decoding: try responsesSample("completed"), as: UTF8.self)),
        ])
        let result = await Collected.of(responsesPlanner(wire, options: .chatGPTPlan()).stream(planRequest()))
        #expect(result.providerError?.kind == .overloaded)
        #expect(wire.requests.count == 1)
    }

    // MARK: consent and keys

    @Test func withoutConsentNothingIsSentAndTheTaskStops() async {
        let wire = ScriptedWire([.sse("data: {}\n\n")])
        let v = vendor("openai")
        let transport = ProviderTransport(consents: settingsConsents(), credentials: FakeCredentials(["openai": "sk-x"]), wire: wire)
        let planner = ResponsesPlanner(info: testModel, vendor: v, transport: transport, options: .apiKey(vendor: v, model: "m"))
        let result = await Collected.of(planner.stream(planRequest()))
        #expect(result.error is TransportRefusal)
        #expect((result.error as? any PlannerFailureReporting)?.plannerFailure == .fatal)
        #expect(wire.requests.isEmpty)
    }

    @Test func anEchoedKeyReachesNeitherTheErrorNorTheLog() async throws {
        let key = "sk-proj-Zx9Yw8Vu7Ts6Rq5Po4Nm3Lk2Ji1Hg0FeDcBa98"
        let sink = MemoryLogSink()
        let log = AppLog(sink: sink)
        let wire = ScriptedWire([
            .json(401, "{\"error\":{\"code\":\"invalid_api_key\",\"message\":\"Incorrect API key provided: \(key)\"}}",
                headers: ["x-request-id": "req_77"])
        ])
        let v = vendor("openai")
        let planner = ResponsesPlanner(
            info: testModel, vendor: v, transport: agreedTransport(v, wire: wire, key: key, log: log),
            options: .apiKey(vendor: v, model: "m"), log: log)
        let result = await Collected.of(planner.stream(planRequest()))
        let error = try #require(result.providerError)
        #expect(error.kind == .unauthorized)
        #expect(error.requestID == "req_77")
        #expect(!error.description.contains(key))
        #expect(!String(describing: result.error as Any).contains(key))
        #expect(sink.lines.contains("provider_error"))
        #expect(sink.lines.contains("unauthorized"))
        #expect(!sink.lines.contains(key))
        #expect(!sink.lines.contains("Zx9Yw8"))
    }
}
