import AppCore
import Foundation
import Testing
import TestSupport

@testable import Providers

/// One short session with the real Gemini Live service: text in, a tool
/// call out, the answer back, the turn ends. Nothing from the screen or the
/// microphone is sent. Runs only with `ZY_LIVE_TESTS=1` and a key in
/// `ZY_GEMINI_LIVE_KEY` (used for this request only, never stored or
/// printed); otherwise it reports SKIPPED.
@Suite struct GeminiLiveRealServiceTests {
    static let keyVariable = "ZY_GEMINI_LIVE_KEY"

    static func ready(_ test: String) -> Bool {
        guard LiveTests.ready(test) else { return false }
        guard let key = ProcessInfo.processInfo.environment[keyVariable], !key.isEmpty else {
            printSkipped(test, reason: "no Gemini key in \(keyVariable)")
            return false
        }
        return true
    }

    @Test(.enabled(if: ready("GeminiLiveRealServiceTests.aToolCallRoundTrip")), .timeLimit(.minutes(1)))
    func aToolCallRoundTrip() async throws {
        let key = try #require(ProcessInfo.processInfo.environment[Self.keyVariable])
        let consents = settingsConsents()
        let transport = ProviderTransport(consents: consents, credentials: FakeCredentials(["gemini": key]), wire: URLSessionWire())
        let model = ProcessInfo.processInfo.environment["ZY_GEMINI_LIVE_MODEL"] ?? GeminiLiveOptions.defaultModel
        let backend = try GeminiLiveBackend(vendor: vendor("gemini"), transport: transport, options: GeminiLiveOptions(model: model))
        consents.grant(backend.consentScope)
        let log = GeminiEventLog(backend.events)

        try await backend.connect(
            instructions: "You test a tool interface. When asked, call the tool exactly as told, then say one short sentence.",
            tools: [GeminiLiveRig.tools[1]])
        try await backend.send(text: "Call the find tool with target \"OK button\" now.")
        #expect(await realTimeUntil(seconds: 30) { !log.toolCalls.isEmpty || log.ended })
        let call = try #require(log.toolCalls.first, "\(log.events) \(String(describing: log.error))")
        #expect(call.name == "find")
        try await backend.reply(to: call, .object(["found": .bool(true), "ref": .string("t1")]))
        #expect(await realTimeUntil(seconds: 30) { log.events.contains(.turnComplete) || log.ended })
        #expect(log.error == nil)
        await backend.close()
    }
}
