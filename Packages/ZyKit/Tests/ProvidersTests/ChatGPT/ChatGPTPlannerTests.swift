import AppCore
import Foundation
import Testing

@testable import Providers

/// Model requests on the ChatGPT plan against the local mock server: the
/// request, the whole error table, and the only retries the route allows.
@Suite(.serialized) struct ChatGPTPlannerTests {
    static let model = ChatGPTModel(slug: "gpt-a", displayName: "GPT A")

    static func signedIn(_ replies: [LocalHTTPServer.Reply] = []) async throws -> (MockSignInServer, SessionRig) {
        let mock = try await MockSignInServer.start { $0.responseReplies = replies }
        let rig = SessionRig.make(mock)
        try await rig.login()
        return (mock, rig)
    }

    static func json(_ status: Int, _ body: String, headers: [String: String] = [:]) -> LocalHTTPServer.Reply {
        LocalHTTPServer.Reply(
            status: status, headers: ["Content-Type": "application/json"].merging(headers) { $1 },
            parts: [.bytes(Data(body.utf8))])
    }

    static func structured(_ status: Int, _ code: String, param: String? = nil) -> LocalHTTPServer.Reply {
        let p = param.map { "\"\($0)\"" } ?? "null"
        return json(status, "{\"error\":{\"code\":\"\(code)\",\"message\":\"m\",\"param\":\(p),\"type\":\"invalid_request_error\"}}", headers: ["x-request-id": "req_abc123"])
    }

    static func failedEvent(_ code: String, after text: String? = nil) -> LocalHTTPServer.Reply {
        var s = ""
        if let text { s += "data: {\"type\":\"response.output_text.delta\",\"delta\":\"\(text)\"}\n\n" }
        s += "data: {\"type\":\"response.failed\",\"response\":{\"error\":{\"code\":\"\(code)\",\"message\":\"m\"}}}\n\n"
        return .sse(s)
    }

    func run(_ rig: SessionRig) async -> Collected {
        await Collected.of(rig.session.planner(for: Self.model).stream(planRequest()))
    }

    @Test func aRequestCarriesTheAccessTokenAndOnlyFieldsTheRouteTakes() async throws {
        let (mock, rig) = try await Self.signedIn()
        defer { mock.stop() }
        let result = await run(rig)
        #expect(result.error == nil)
        #expect(result.finished)
        #expect(result.text == "click 10 20\n")

        let request = try #require(mock.requests("/v1/responses").first)
        #expect(request.headers["authorization"] == "Bearer " + (mock.snapshot.currentAccess ?? "?"))
        let body = try #require(try JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        #expect(body["model"] as? String == "gpt-a")
        #expect(body["stream"] as? Bool == true)
        #expect(body["store"] as? Bool == false)
        #expect(body["instructions"] as? String == planRequest().instructions)
        for refused in ResponsesOptions.refusedOnChatGPTPlan { #expect(body[refused] == nil, "\(refused)") }
        let input = try #require(body["input"] as? [[String: Any]])
        #expect(input.count == 1 && input[0]["role"] as? String == "user", "no system-role message")

        // The sign-in server never sees the access token.
        for r in mock.server.requests where !r.path.hasPrefix("/v1/") { #expect(r.headers["authorization"] == nil) }
    }

    @Test func aTokenNearExpiryIsRefreshedBeforeTheRequest() async throws {
        let (mock, rig) = try await Self.signedIn()
        defer { mock.stop() }
        mock.now.advance(3500)
        let result = await run(rig)
        #expect(result.finished)
        #expect(await rig.session.refreshRequestsSent == 1)
        let request = try #require(mock.requests("/v1/responses").first)
        #expect(request.headers["authorization"] == "Bearer " + (mock.snapshot.currentAccess ?? "?"))
    }

    struct Case: Sendable, CustomTestStringConvertible {
        var name: String
        var replies: [LocalHTTPServer.Reply]
        var reason: ChatGPTError.Reason
        var failure: PlannerFailure
        var recovery: ChatGPTError.Recovery
        var requests: Int
        var waits: [Double] = []
        var testDescription: String { name }
    }

    static let errorTable: [Case] = [
        Case(
            name: "usage limit 429", replies: [structured(429, "subscription_sharing_usage_limit_exceeded")],
            reason: .usageLimitReached, failure: .quota, recovery: .manageUsage, requests: 1),
        Case(
            name: "usage limit mid-stream", replies: [failedEvent("subscription_sharing_usage_limit_exceeded")],
            reason: .usageLimitReached, failure: .quota, recovery: .manageUsage, requests: 1),
        Case(
            name: "usage unavailable 503",
            replies: Array(repeating: structured(503, "subscription_sharing_usage_unavailable"), count: 3),
            reason: .usageUnavailable, failure: .fatal, recovery: .retryLater, requests: 3, waits: [2, 6]),
        Case(
            name: "usage unavailable mid-stream",
            replies: Array(repeating: failedEvent("subscription_sharing_usage_unavailable"), count: 3),
            reason: .usageUnavailable, failure: .fatal, recovery: .retryLater, requests: 3, waits: [2, 6]),
        Case(
            name: "user unavailable 503",
            replies: Array(repeating: structured(503, "subscription_sharing_user_unavailable"), count: 3),
            reason: .userUnavailable, failure: .fatal, recovery: .retryLater, requests: 3, waits: [2, 6]),
        Case(
            name: "not eligible 403", replies: [structured(403, "subscription_sharing_user_not_eligible")],
            reason: .userNotEligible, failure: .fatal, recovery: .useAnotherService, requests: 1),
        Case(
            name: "unsupported capability 400",
            replies: [structured(400, "subscription_sharing_unsupported_capability", param: "reasoning.effort")],
            reason: .unsupportedCapability, failure: .fatal, recovery: .useAnotherService, requests: 1),
        Case(
            name: "invalid user 401",
            replies: Array(repeating: structured(401, "subscription_sharing_invalid_user"), count: 2),
            reason: .invalidUser, failure: .fatal, recovery: .retryLater, requests: 2),
        Case(
            name: "route not supported 403", replies: [structured(403, "subscription_sharing_route_not_supported")],
            reason: .routeNotSupported, failure: .fatal, recovery: .retryLater, requests: 1),
        Case(
            name: "chatpass scope 403", replies: [structured(403, "chatpass_v2_scope_not_authorized")],
            reason: .permissionNotAuthorized, failure: .fatal, recovery: .retryLater, requests: 1),
        Case(
            name: "chatpass context 403", replies: [structured(403, "chatpass_v2_invalid_authorization_context")],
            reason: .permissionNotAuthorized, failure: .fatal, recovery: .retryLater, requests: 1),
        Case(
            name: "admission 401", replies: [json(401, #"{"detail":"Unauthorized"}"#)],
            reason: .admissionUnauthorized, failure: .fatal, recovery: .retryLater, requests: 1),
        Case(
            name: "admission 403", replies: [json(403, #"{"detail":"Not available in your region"}"#)],
            reason: .admissionForbidden, failure: .fatal, recovery: .useAnotherService, requests: 1),
        Case(
            name: "admission 503", replies: Array(repeating: json(503, #"{"detail":"Direct routing unavailable"}"#), count: 3),
            reason: .admissionUnavailable, failure: .fatal, recovery: .retryLater, requests: 3, waits: [2, 6]),
    ]

    @Test(arguments: errorTable)
    func everyErrorCodeHasItsMeaningAndItsRetries(_ c: Case) async throws {
        let (mock, rig) = try await Self.signedIn(c.replies)
        defer { mock.stop() }
        let result = await run(rig)
        let error = try #require(result.error as? ChatGPTError, "\(String(describing: result.error))")
        #expect(error.reason == c.reason)
        #expect(error.plannerFailure == c.failure)
        #expect(error.recovery == c.recovery)
        #expect(error.messageKey.hasPrefix("errors.chatgpt."))
        #expect(mock.requests("/v1/responses").count == c.requests)
        #expect(rig.sleeper.recorded == c.waits)
        if c.reason == .unsupportedCapability { #expect(error.param == "reasoning.effort") }
        if c.replies.first?.headers["x-request-id"] != nil { #expect(error.requestID == "req_abc123") }
        // The sign-in stays for every request error.
        #expect(try await rig.session.currentRecord()?.hasTokens == true)
    }

    @Test func anInvalidUserIsRefreshedOnceAndRetriedWithTheNewToken() async throws {
        let (mock, rig) = try await Self.signedIn([Self.structured(401, "subscription_sharing_invalid_user")])
        defer { mock.stop() }
        let oldAccess = mock.snapshot.currentAccess
        let result = await run(rig)
        #expect(result.error == nil && result.finished)
        #expect(await rig.session.refreshRequestsSent == 1)
        let requests = mock.requests("/v1/responses")
        #expect(requests.count == 2)
        #expect(requests[0].headers["authorization"] == "Bearer " + (oldAccess ?? "?"))
        #expect(requests[1].headers["authorization"] == "Bearer " + (mock.snapshot.currentAccess ?? "?"))
        #expect(oldAccess != mock.snapshot.currentAccess)
    }

    @Test func anInvalidUserWhoseRefreshIsRefusedNeedsASignIn() async throws {
        let (mock, rig) = try await Self.signedIn([Self.structured(401, "subscription_sharing_invalid_user")])
        defer { mock.stop() }
        mock.configure { $0.refreshReplies = [.init(status: 400, body: #"{"error":"refresh_token_invalidated"}"#)] }
        let result = await run(rig)
        #expect((result.error as? ChatGPTError)?.reason == .signInRequired)
        #expect(mock.requests("/v1/responses").count == 1)
    }

    @Test func anInvalidUserBeforeTheEarliestRefreshTimeIsReportedAsIs() async throws {
        let mock = try await MockSignInServer.start {
            $0.responseReplies = [ChatGPTPlannerTests.structured(401, "subscription_sharing_invalid_user")]
            $0.earliestRefreshAt = .seconds(1_800_001_000)
        }
        defer { mock.stop() }
        let rig = SessionRig.make(mock)
        try await rig.login()
        let result = await run(rig)
        #expect((result.error as? ChatGPTError)?.reason == .invalidUser)
        #expect(await rig.session.refreshRequestsSent == 0)
        #expect(mock.requests("/v1/responses").count == 1)
    }

    @Test func aTemporaryUsageErrorThenSuccessGivesTheReply() async throws {
        let (mock, rig) = try await Self.signedIn([Self.structured(503, "subscription_sharing_usage_unavailable")])
        defer { mock.stop() }
        let result = await run(rig)
        #expect(result.finished && result.text == "click 10 20\n")
        #expect(mock.requests("/v1/responses").count == 2)
        #expect(rig.sleeper.recorded == [2])
    }

    @Test func refusedOptionalFieldsAreLeftOutFromThenOn() async throws {
        // The route's answer to `reasoning` is not documented: a 400 sends
        // the request once more without it, and later requests leave it out.
        let (mock, rig) = try await Self.signedIn([Self.structured(400, "unsupported_parameter", param: "reasoning")])
        defer { mock.stop() }
        let model = ModelInfo(vendor: "chatgpt", model: "gpt-optional", displayName: "m", seesImages: true, coordinates: .pixels)
        let planner = ChatGPTPlanner(
            info: model, session: rig.session, extraFields: ["reasoning": .object(["effort": .string("none")])],
            imageDetail: "original", sleep: { _ in })
        let first = await Collected.of(planner.stream(planRequest()))
        #expect(first.error == nil && first.text == "click 10 20\n", "\(String(describing: first.error))")
        _ = await Collected.of(planner.stream(planRequest()))
        let bodies = try mock.requests("/v1/responses").map {
            try #require(try JSONSerialization.jsonObject(with: $0.body) as? [String: Any])
        }
        #expect(bodies.map { $0["reasoning"] != nil } == [true, false, false])
        #expect(ChatGPTPlanner.refusedModels.contains("gpt-optional"))
    }

    @Test func aRefusalWithoutOptionalFieldsIsNotSentAgain() async throws {
        let (mock, rig) = try await Self.signedIn([Self.structured(400, "unsupported_parameter", param: "x")])
        defer { mock.stop() }
        let result = await run(rig)
        #expect(result.error != nil)
        #expect(mock.requests("/v1/responses").count == 1)
    }

    @Test func nothingIsRetriedOnceTextArrived() async throws {
        let (mock, rig) = try await Self.signedIn([Self.failedEvent("subscription_sharing_usage_unavailable", after: "click 1 2\\n")])
        defer { mock.stop() }
        let result = await run(rig)
        #expect(result.text == "click 1 2\n")
        #expect((result.error as? ChatGPTError)?.reason == .usageUnavailable)
        #expect(mock.requests("/v1/responses").count == 1)
        #expect(rig.sleeper.recorded.isEmpty)
    }

    @Test func aDroppedStreamIsNotRetriedOnThisRoute() async throws {
        let (mock, rig) = try await Self.signedIn([
            .sse("data: {\"type\":\"response.created\"}\n\n"), .init(status: 502, parts: [.bytes(Data("bad gateway".utf8))]),
        ])
        defer { mock.stop() }
        let first = await run(rig)
        #expect((first.error as? ProviderError)?.kind == .truncated)
        let second = await run(rig)
        #expect((second.error as? ProviderError)?.kind == .overloaded)
        #expect(mock.requests("/v1/responses").count == 2, "one request per plan, no automatic retry")
    }

    @Test func cancellingTheConsumerStopsTheRequest() async throws {
        let (mock, rig) = try await Self.signedIn([
            LocalHTTPServer.Reply(
                status: 200, headers: ["Content-Type": "text/event-stream"],
                parts: [.bytes(Data("data: {\"type\":\"response.output_text.delta\",\"delta\":\"wait\"}\n\n".utf8)), .hold])
        ])
        defer { mock.stop() }
        let stream = rig.session.planner(for: Self.model).stream(planRequest())
        let reader = Task { () -> (any Error)? in
            do {
                for try await _ in stream {}
                return nil
            } catch { return error }
        }
        try await waitUntil { !mock.requests("/v1/responses").isEmpty }
        try await Task.sleep(for: .milliseconds(50))
        reader.cancel()
        let ended = await reader.value
        #expect(ended == nil || ended is CancellationError, "the stream ends without a reply")
        let closed = await mock.server.waitForClose(mock.server.requests.last!.connection, since: .now)
        #expect(closed != nil)
    }

    // MARK: models

    @Test func theModelListKeepsListedModelsInOrderAndIsReadOncePerAccount() async throws {
        let (mock, rig) = try await Self.signedIn()
        defer { mock.stop() }
        let models = try await rig.session.models()
        #expect(models == [ChatGPTModel(slug: "gpt-a", displayName: "GPT A"), ChatGPTModel(slug: "gpt-b", displayName: "GPT B")])
        #expect(models[0].modelInfo.vendor == "chatgpt" && models[0].modelInfo.model == "gpt-a")
        let request = try #require(mock.requests("/v1/models").first)
        #expect(request.headers["authorization"] == "Bearer " + (mock.snapshot.currentAccess ?? "?"))
        _ = try await rig.session.models()
        #expect(mock.requests("/v1/models").count == 1)

        // Another account: read again.
        mock.configure {
            $0.subject = "user-0002"
            $0.issuedClientID = "oaiapp_test0002"
        }
        try await rig.login(.newAccount)
        _ = try await rig.session.models()
        #expect(mock.requests("/v1/models").count == 2)
        #expect(try await rig.session.accounts().count == 2)
    }

    @Test func aModelListErrorHasItsChatGPTMeaning() async throws {
        let mock = try await MockSignInServer.start {
            $0.modelsReply = .init(status: 403, body: #"{"error":{"code":"subscription_sharing_user_not_eligible"}}"#)
        }
        defer { mock.stop() }
        let rig = SessionRig.make(mock)
        try await rig.login()
        #expect(await SessionRig.reason { _ = try await rig.session.models() } == .userNotEligible)
    }

    @Test func switchingToASavedAccountUsesItsOwnTokens() async throws {
        let (mock, rig) = try await Self.signedIn()
        defer { mock.stop() }
        let first = try #require(try await rig.session.currentRecord())
        mock.configure {
            $0.subject = "user-0002"
            $0.issuedClientID = "oaiapp_test0002"
        }
        try await rig.login(.newAccount)
        try await rig.session.use(first.key)
        _ = await run(rig)
        #expect(mock.requests("/v1/responses").last?.headers["authorization"] == "Bearer " + (first.accessToken?.raw ?? "?"))
    }
}
