import AppCore
import Foundation
import Testing

@testable import Providers

/// OpenAI recognition for hold-to-talk: what goes out, what comes back, and
/// that nothing goes out without the user's agreement.
@Suite struct OpenAITranscriptionTests {
    private let wav = Data("RIFF....WAVEfmt ".utf8) + Data(repeating: 7, count: 64)

    private func transcription(_ wire: RecordingWire, agreed: Bool = true) -> OpenAITranscription {
        let consents = settingsConsents()
        let openAI = vendor("openai")
        if agreed { agree(consents, openAI, OpenAITranscription.carries) }
        let transport = ProviderTransport(consents: consents, credentials: FakeCredentials(["openai": "sk-test-key"]), wire: wire)
        return OpenAITranscription(vendor: openAI, transport: transport)
    }

    @Test func sendsTheRecordingTheModelAndTheHintsButNoLanguage() async throws {
        let wire = RecordingWire(body: [Data(#"{"text":"  打开 Safari  "}"#.utf8)])
        let text = try await transcription(wire).transcribe(wav: wav, hints: ["Safari", " 备忘录 ", ""])
        #expect(text == "打开 Safari")

        let request = try #require(wire.requests.first).urlRequest
        #expect(request.url?.absoluteString == "https://api.openai.com/v1/audio/transcriptions")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test-key")
        let type = try #require(request.value(forHTTPHeaderField: "Content-Type"))
        #expect(type.hasPrefix("multipart/form-data; boundary="))
        let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
        #expect(body.contains("name=\"model\"\r\n\r\ngpt-4o-transcribe\r\n"))
        #expect(body.contains("name=\"prompt\"\r\n\r\nSafari, 备忘录\r\n"))
        #expect(body.contains("filename=\"speech.wav\""))
        // The model decides the language: none is sent.
        #expect(!body.contains("name=\"language\""))
    }

    @Test func withoutTheUsersAgreementNothingIsSent() async throws {
        let wire = RecordingWire(body: [Data(#"{"text":"hi"}"#.utf8)])
        await #expect(throws: TransportRefusal.self) {
            _ = try await transcription(wire, agreed: false).transcribe(wav: wav, hints: [])
        }
        #expect(wire.requests.isEmpty)
    }

    @Test func aRefusedKeyIsAProviderError() async throws {
        let body = Data(#"{"error":{"message":"Incorrect API key provided","type":"invalid_request_error","code":"invalid_api_key"}}"#.utf8)
        let wire = RecordingWire(status: 401, body: [body])
        do {
            _ = try await transcription(wire).transcribe(wav: wav, hints: [])
            Issue.record("expected an error")
        } catch let error as ProviderError {
            #expect(error.kind == .unauthorized)
        }
    }

    @Test func aReplyWithoutTextIsABadReply() async throws {
        let wire = RecordingWire(body: [Data(#"{"nope":1}"#.utf8)])
        await #expect(throws: OpenAITranscription.Failure.badReply) {
            _ = try await transcription(wire).transcribe(wav: wav, hints: [])
        }
    }

    @Test func hintsAreCutAtTheLimitAndEmptyHintsSendNoPrompt() {
        #expect(OpenAITranscription.prompt([]) == nil)
        #expect(OpenAITranscription.prompt(["  ", ""]) == nil)
        let many = (0..<500).map { "word\($0)" }
        let prompt = OpenAITranscription.prompt(many) ?? ""
        #expect(!prompt.isEmpty && prompt.count <= OpenAITranscription.promptLimit)
        #expect(prompt.hasPrefix("word0, word1, "))
        #expect(!prompt.hasSuffix(","))
    }

    @Test func notReadyWithoutAgreementOrKey() {
        let openAI = vendor("openai")
        let consents = settingsConsents()
        let empty = KeychainStore(service: "ai.z-y.zydive.tests.none-\(UUID().uuidString)")
        #expect(OpenAITranscription.ready(vendor: openAI, consents: consents, keys: empty) == nil)
        agree(consents, openAI, OpenAITranscription.carries)
        // Agreed, but no key saved.
        #expect(OpenAITranscription.ready(vendor: openAI, consents: consents, keys: empty) == nil)
        // Another vendor is never used for this.
        #expect(OpenAITranscription.ready(vendor: vendor("deepseek"), consents: consents, keys: empty) == nil)
    }

    @Test func theScopeCoversTheVoiceAndTheHints() throws {
        let scope = try #require(OpenAITranscription.scope(for: vendor("openai")))
        #expect(scope.vendor == "openai")
        #expect(scope.categories == [.voice, .personalContext])
    }
}
