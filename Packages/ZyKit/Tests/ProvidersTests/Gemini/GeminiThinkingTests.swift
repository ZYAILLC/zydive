import AppCore
import Foundation
import Testing

@testable import Providers

/// The lowest thinking setting per Gemini model name, and the decoder's
/// reading of finish reasons and Gemini error bodies.
@Suite struct GeminiThinkingTests {
    @Test(arguments: [
        ("gemini-2.5-flash", GeminiThinking.budget(0)),
        ("gemini-2.5-flash-lite", .budget(0)),
        ("models/gemini-2.5-flash-preview-09-2025", .budget(0)),
        ("gemini-2.5-pro", .modelDefault),
        ("gemini-2.0-flash", .modelDefault),
        ("gemini-1.5-flash", .modelDefault),
        ("gemini-3-flash-preview", .level("minimal")),
        ("gemini-3.1-flash-lite", .level("minimal")),
        ("gemini-3.5-flash-lite", .level("minimal")),
        ("gemini-3.6-flash", .level("minimal")),
        ("gemini-3-pro-preview", .level("low")),
        ("gemini-3.1-pro-preview", .level("low")),
        ("gemini-3.8-flash", .level("low")),
        ("gemini-3.10-flash", .level("low")),
        ("gemini-4-carbon", .level("low")),
        ("gemini-4-neon", .level("low")),
        ("gemini-4-hydrogen", .level("low")),
        ("gemini-5-flash", .level("low")),
        ("gemini-2.5-flash-image", .modelDefault),
        ("gemini-2.5-flash-preview-tts", .modelDefault),
        ("gemini-2.5-flash-native-audio-preview-09-2025", .modelDefault),
        ("gemini-3.1-flash-lite-image", .modelDefault),
        ("gemini-4-carbon-live", .modelDefault),
        ("gemini-embedding-001", .unknown),
        ("gemini-nano-banana-3", .unknown),
        ("gemini-flash-latest", .unknown),
        ("learnlm-2.0-flash", .unknown),
        ("gemini-", .unknown),
        ("gemini-3.x-flash", .unknown),
    ])
    func theLowestSettingFollowsTheModelFamily(_ model: String, _ expected: GeminiThinking) {
        #expect(GeminiThinking.lowest(for: model) == expected)
    }

    @Test func levelsAndBudgetsAreNeverSentTogether() {
        for model in ["gemini-2.5-flash", "gemini-3-flash-preview", "gemini-3.8-flash", "gemini-4-hydrogen"] {
            let config = GeminiThinking.lowest(for: model).thinkingConfig ?? [:]
            #expect(config.count == 1, "\(model)")
        }
        #expect(GeminiThinking.budget(0).thinkingConfig == ["thinkingBudget": .number(0)])
        #expect(GeminiThinking.level("low").thinkingConfig == ["thinkingLevel": .string("low")])
        #expect(GeminiThinking.modelDefault.thinkingConfig == nil)
    }

    @Test func temperatureIsSetOnTwoPointXModelsOnly() {
        let v = vendor("gemini")
        #expect(GeminiOptions.apiKey(vendor: v, model: "gemini-2.5-flash").temperature == 0.2)
        #expect(GeminiOptions.apiKey(vendor: v, model: "gemini-3-flash-preview").temperature == nil)
        #expect(GeminiOptions.apiKey(vendor: v, model: "gemini-4-carbon").temperature == nil)
        #expect(GeminiOptions.apiKey(vendor: v, model: "custom-model").temperature == nil)
    }

    // MARK: finish reasons

    @Test(arguments: [
        ("STOP", GeminiEventDecoder.Outcome.completed),
        ("MAX_TOKENS", .failed(ProviderError(.truncated, code: "max_tokens"))),
        ("CONTINUATION", .failed(ProviderError(.truncated, code: "continuation"))),
        ("SAFETY", .failed(ProviderError(.refused, code: "safety"))),
        ("RECITATION", .failed(ProviderError(.refused, code: "recitation"))),
        ("PROHIBITED_CONTENT", .failed(ProviderError(.refused, code: "prohibited_content"))),
        ("SPII", .failed(ProviderError(.refused, code: "spii"))),
        ("IMAGE_SAFETY", .failed(ProviderError(.refused, code: "image_safety"))),
        ("MISSING_THOUGHT_SIGNATURE", .failed(ProviderError(.badReply, code: "missing_thought_signature"))),
        ("MALFORMED_FUNCTION_CALL", .failed(ProviderError(.badReply, code: "malformed_function_call"))),
        ("OTHER", .failed(ProviderError(.badReply, code: "other"))),
        ("SOMETHING_NEW", .failed(ProviderError(.badReply, code: "something_new"))),
    ])
    func finishReasonsMeanWhatTheReferenceSays(_ reason: String, _ outcome: GeminiEventDecoder.Outcome) {
        #expect(GeminiEventDecoder.outcome(of: reason) == outcome)
    }

    @Test func eventsAfterAnUnfinishedEventWithoutAReasonAreKeptReading() throws {
        var decoder = GeminiEventDecoder()
        let a = try decoder.decode(ServerSentEvent(data: #"{"candidates":[{"content":{"parts":[{"text":"a"},{"text":"b"}]},"index":0}]}"#))
        #expect(a == [.text("a"), .text("b")])
        let b = try decoder.decode(ServerSentEvent(data: #"{"candidates":[{"content":{"parts":[]},"finishReason":"FINISH_REASON_UNSPECIFIED"}]}"#))
        #expect(b.isEmpty)
        let c = try decoder.decode(ServerSentEvent(data: #"{"candidates":[{"content":{"parts":[{"functionCall":{"name":"x"}}]},"finishReason":"STOP"}]}"#))
        #expect(c == [.completed])
    }

    // MARK: error bodies

    @Test func aPerMinuteLimitWithoutRetryInfoUsesTheRetryAfterHeader() {
        let body = Data(#"{"error":{"code":429,"message":"Resource has been exhausted (e.g. check quota).","status":"RESOURCE_EXHAUSTED"}}"#.utf8)
        let error = GeminiErrors.http(status: 429, headers: ["retry-after": "4"], body: body)
        #expect(error.kind == .rateLimited(retryAfter: 4))
    }

    @Test func aZeroLimitIsAQuotaNotAWait() {
        let body = Data(
            #"{"error":{"code":429,"message":"Quota exceeded for metric: generate_content_free_tier_requests, limit: 0, model: gemini-4-hydrogen","status":"RESOURCE_EXHAUSTED","details":[{"@type":"type.googleapis.com/google.rpc.QuotaFailure","violations":[{"quotaId":"GenerateRequestsPerMinutePerProjectPerModel-FreeTier"}]}]}}"#.utf8)
        #expect(GeminiErrors.http(status: 429, headers: [:], body: body).kind == .quotaExceeded)
    }

    @Test func anErrorInsideTheStreamKeepsNoHTTPStatus() {
        let error = GeminiErrors.streamed(["error": ["code": 429, "message": "slow down", "status": "RESOURCE_EXHAUSTED"]])
        #expect(error.kind == .rateLimited(retryAfter: nil))
        #expect(error.status == nil)
        #expect(error.code == "RESOURCE_EXHAUSTED")
    }

    @Test(arguments: [("17s", 17.0), ("0.5s", 0.5), (" 3s ", 3.0)])
    func retryDelaysAreReadInSeconds(_ text: String, _ seconds: Double) {
        #expect(GeminiErrors.seconds(text) == seconds)
    }

    @Test(arguments: ["17", "s", "-1s", "abc", "1m"])
    func otherRetryDelaysAreIgnored(_ text: String) {
        #expect(GeminiErrors.seconds(text) == nil)
    }
}
