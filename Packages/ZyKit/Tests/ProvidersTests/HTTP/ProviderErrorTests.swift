import AppCore
import Foundation
import Testing

@testable import Providers

/// HTTP answers and in-stream errors become the same few kinds, keep the
/// status, code and request id, and never carry a key.
@Suite struct ProviderErrorTests {
    struct Case: Sendable, CustomTestStringConvertible {
        var status: Int
        var body: String
        var headers: [String: String] = [:]
        var kind: ProviderError.Kind
        var testDescription: String { "\(status) \(body.prefix(60))" }
    }

    static let httpCases: [Case] = [
        Case(
            status: 401,
            body: #"{"error":{"message":"Incorrect API key provided.","type":"invalid_request_error","param":null,"code":"invalid_api_key"}}"#,
            kind: .unauthorized),
        Case(status: 401, body: "Unauthorized", kind: .unauthorized),
        Case(
            status: 403,
            body: #"{"error":{"code":"unsupported_country_region_territory","message":"Country, region, or territory not supported","param":null,"type":"request_forbidden"}}"#,
            kind: .forbidden(region: true)),
        Case(status: 403, body: #"{"error":{"message":"Project does not have access."}}"#, kind: .forbidden(region: false)),
        Case(
            status: 429,
            body: #"{"error":{"message":"You exceeded your current quota, please check your plan and billing details.","type":"insufficient_quota","param":null,"code":"insufficient_quota"}}"#,
            kind: .quotaExceeded),
        Case(
            status: 429,
            body: #"{"error":{"message":"Rate limit reached for requests","type":"requests","param":null,"code":"rate_limit_exceeded"}}"#,
            headers: ["retry-after": "7"], kind: .rateLimited(retryAfter: 7)),
        Case(status: 429, body: "slow down", headers: ["retry-after-ms": "1500"], kind: .rateLimited(retryAfter: 1.5)),
        Case(
            status: 429,
            body: #"{"error":{"code":"subscription_sharing_usage_limit_exceeded","message":"Usage limit reached."}}"#,
            kind: .quotaExceeded),
        Case(
            status: 404,
            body: #"{"error":{"message":"The model `gpt-nope` does not exist or you do not have access to it.","type":"invalid_request_error","param":null,"code":"model_not_found"}}"#,
            kind: .modelUnavailable),
        Case(
            status: 400,
            body: #"{"error":{"message":"Unsupported parameter: 'temperature' is not supported with this model.","type":"invalid_request_error","param":"temperature","code":"unsupported_parameter"}}"#,
            kind: .unsupported(param: "temperature")),
        Case(status: 400, body: #"{"error":{"message":"Bad input","param":"input"}}"#, kind: .unsupported(param: "input")),
        Case(status: 402, body: #"{"error":{"message":"Insufficient credits"}}"#, kind: .quotaExceeded),
        Case(status: 503, body: #"{"error":{"message":"The engine is currently overloaded"}}"#, kind: .overloaded),
        Case(status: 529, body: #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#, kind: .overloaded),
        Case(status: 500, body: "<html>Internal Server Error</html>", kind: .overloaded),
        Case(status: 408, body: "", kind: .network),
        Case(status: 302, body: "", kind: .badReply),
        Case(status: 418, body: "teapot", kind: .badReply),
        // Gemini's list-wrapped error.
        Case(
            status: 403,
            body: #"[{"error":{"code":403,"message":"User location is not supported for the API use.","status":"PERMISSION_DENIED"}}]"#,
            kind: .forbidden(region: true)),
        // The ChatGPT route's direct-access refusal before the stream starts.
        Case(status: 401, body: #"{"detail":"Unauthorized"}"#, kind: .unauthorized),
    ]

    @Test(arguments: httpCases)
    func classifiesHTTPAnswers(_ c: Case) {
        let error = ProviderError.http(
            status: c.status, headers: c.headers.merging(["x-request-id": "req_8f3a2b1c"]) { $1 }, body: Data(c.body.utf8))
        #expect(error.kind == c.kind)
        #expect(error.status == c.status)
        #expect(error.requestID == "req_8f3a2b1c")
    }

    @Test func keepsTheCodeAndParam() {
        let error = ProviderError.http(
            status: 400, headers: [:],
            body: Data(#"{"error":{"message":"x","param":"reasoning.effort","code":"unsupported_value"}}"#.utf8))
        #expect(error.code == "unsupported_value")
        #expect(error.param == "reasoning.effort")
        #expect(error.kind == .unsupported(param: "reasoning.effort"))
    }

    @Test func failureKindsMapToWhatTheLoopDoes() {
        #expect(ProviderError(.quotaExceeded).plannerFailure == .quota)
        for kind: ProviderError.Kind in [.unauthorized, .forbidden(region: true), .modelUnavailable, .unsupported(param: nil), .refused] {
            #expect(ProviderError(kind).plannerFailure == .fatal, "\(kind)")
        }
        for kind: ProviderError.Kind in [.network, .overloaded, .truncated, .rateLimited(retryAfter: nil), .badReply] {
            #expect(ProviderError(kind).plannerFailure == .network, "\(kind)")
        }
        #expect(TransportRefusal.missingKey.plannerFailure == .fatal)
    }

    @Test func urlErrorsBecomeNetworkAndCancellingStaysCancelling() {
        let timedOut = ProviderError.wrap(URLError(.timedOut)) as? ProviderError
        #expect(timedOut?.kind == .network)
        #expect(timedOut?.code == "url_1001")
        #expect(ProviderError.wrap(URLError(.cancelled)) is CancellationError)
        #expect(ProviderError.wrap(TransportRefusal.missingKey) is TransportRefusal)
    }

    @Test func classifiesStreamedErrors() {
        let failed: [String: Any] = [
            "type": "response.failed",
            "response": ["error": ["code": "subscription_sharing_usage_limit_exceeded", "message": "limit"]],
        ]
        #expect(ProviderError.streamed(failed, fallback: .overloaded).kind == .quotaExceeded)
        let unknown: [String: Any] = ["type": "response.failed", "response": ["error": ["code": "something_new"]]]
        #expect(ProviderError.streamed(unknown, fallback: .overloaded).kind == .overloaded)
        let error: [String: Any] = ["type": "error", "code": "unsupported_parameter", "param": "detail", "message": "no"]
        let e = ProviderError.streamed(error)
        #expect(e.kind == .unsupported(param: "detail"))
        #expect(e.code == "unsupported_parameter")
    }

    // MARK: keys never survive

    static let key = "sk-proj-" + "Ab3dE5fG7hJ9kL1mN3pQ5rS7tU9vW1xY3zA5bC7d"
    static let jwt = "eyJhbGciOiJSUzI1NiIsImtpZCI6IjEifQ.eyJzdWIiOiJ1c2VyLTEyMyJ9.c2lnbmF0dXJlLXZhbHVlLWhlcmU"

    @Test(arguments: [
        "Incorrect API key provided: \(key). You can find your API key at https://platform.openai.com/account/api-keys.",
        "Authorization: Bearer \(key)",
        "request to https://api.example.com/v1/x?key=AIzaSyA1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q was refused",
        "{\"api_key\": \"\(key)\"}",
        "token \(jwt) expired",
        "x-api-key: q8W3e9R2t7Y1u6I0o5P4a3S8d2F7g1H6",
        "proxy https://user:pa55word@proxy.local:8080 refused",
        "Incorrect API key provided: sk-proj-Ab3d************************7d",
        "key 9f8e7d6c5b4a39281706f5e4d3c2b1a0Z9Y8X7W6 rejected",
    ])
    func scrubsKeysFromMessages(_ message: String) {
        let body = Data("{\"error\":{\"message\":\(String(reflecting: message)),\"code\":\"invalid_api_key\"}}".utf8)
        let error = ProviderError.http(status: 401, headers: [:], body: body)
        let shown = error.description
        for secret in [Self.key, Self.jwt, "AIzaSyA1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q", "q8W3e9R2t7Y1u6I0o5P4a3S8d2F7g1H6", "pa55word",
            "Ab3d****", "9f8e7d6c5b4a39281706f5e4d3c2b1a0Z9Y8X7W6"]
        {
            #expect(!shown.contains(secret), "\(shown)")
        }
        #expect(shown.contains(SecretScrubber.mark))
        #expect(error.kind == .unauthorized)
    }

    @Test func keepsWordsModelNamesRequestIDsAndAddresses() {
        let text =
            "The model gpt-6-luna-2026-12-01 does not exist (request id 8f1a2b3c4d5e6f708192a3b4c5d6e7f8, req_0123456789abcdefABCDEF) see https://platform.openai.com/docs/models 550e8400-e29b-41d4-a716-446655440000"
        #expect(SecretScrubber.scrub(text, limit: 1000) == text)
    }

    @Test func scrubsBeforeCuttingSoNoHalfKeyIsLeft() {
        let message = String(repeating: "a ", count: 95) + Self.key
        let shown = SecretScrubber.scrub(message)
        #expect(shown.count <= 200)
        #expect(!shown.contains("sk-proj"))
        #expect(!shown.contains("Ab3dE5"))
    }

    @Test func aNonJSONErrorBodyIsScrubbedToo() {
        let error = ProviderError.http(status: 502, headers: [:], body: Data("bad gateway for Bearer \(Self.key)".utf8))
        #expect(error.kind == .overloaded)
        let message = error.message ?? ""
        #expect(!message.contains(Self.key))
    }
}
