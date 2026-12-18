import AppCore
import Foundation
import Testing

@testable import Providers

/// The setup message, client messages, audio framing and the reading of
/// server messages, against the documented shapes and the samples.
@Suite struct GeminiLiveWireFormatTests {
    func setup(_ options: GeminiLiveOptions = GeminiLiveOptions(), handle: String? = nil) -> [String: JSONValue] {
        let message = GeminiLiveSetup.message(
            options: options, instructions: "Operate the Mac.", tools: GeminiLiveRig.tools, handle: handle)
        return message.objectValue?["setup"]?.objectValue ?? [:]
    }

    @Test func theSocketGoesToTheRealtimeAddressOfTheSameVendor() throws {
        let (socketVendor, path) = try GeminiLiveSetup.endpoint(for: vendor("gemini"))
        #expect(socketVendor.id == "gemini")
        #expect(socketVendor.auth.scheme == .xGoogAPIKey)
        #expect(socketVendor.baseURL?.normalized == "https://generativelanguage.googleapis.com/ws")
        #expect(path == "/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")

        var v1 = vendor("gemini")
        v1.baseURL = try ServiceAddress("https://generativelanguage.googleapis.com/v1alpha/")
        #expect(try GeminiLiveSetup.endpoint(for: v1).path.contains(".v1alpha.GenerativeService"))
    }

    @Test func theSetupAsksForAudioTranscriptsCompressionAndResumption() {
        let s = setup()
        #expect(s["model"] == .string("models/gemini-live-1"))
        let generation = s["generationConfig"]?.objectValue
        #expect(generation?["responseModalities"] == .array([.string("AUDIO")]))
        #expect(generation?["mediaResolution"] == .string("MEDIA_RESOLUTION_LOW"))
        #expect(generation?["thinkingConfig"] == nil)
        #expect(s["systemInstruction"] == .object(["parts": .array([.object(["text": .string("Operate the Mac.")])])]))
        #expect(s["outputAudioTranscription"] == .object([:]))
        #expect(s["inputAudioTranscription"] == .object([:]))
        #expect(s["contextWindowCompression"] == .object(["slidingWindow": .object([:])]))
        #expect(s["sessionResumption"] == .object([:]))
        let input = s["realtimeInputConfig"]?.objectValue
        #expect(input?["activityHandling"] == .string("START_OF_ACTIVITY_INTERRUPTS"))
        #expect(input?["automaticActivityDetection"] == .object(["silenceDurationMs": .number(500)]))
    }

    @Test func toolsAreBlockingUnlessThinkingNeedsThemNonBlocking() throws {
        func declarations(_ s: [String: JSONValue]) -> [[String: JSONValue]] {
            guard case .array(let tools)? = s["tools"], case .array(let list)? = tools.first?.objectValue?["functionDeclarations"]
            else { return [] }
            return list.compactMap(\.objectValue)
        }
        let plain = declarations(setup())
        #expect(plain.map { $0["name"] } == [.string("act"), .string("find")])
        #expect(plain.allSatisfy { $0["behavior"] == .string("BLOCKING") })
        #expect(plain[0]["parameters"] == GeminiLiveRig.tools[0].parameters)

        let thinking = setup(GeminiLiveOptions(thinkingLevel: "low"))
        #expect(thinking["generationConfig"]?.objectValue?["thinkingConfig"] == .object(["thinkingLevel": .string("low")]))
        #expect(declarations(thinking).allSatisfy { $0["behavior"] == .string("NON_BLOCKING") })
        #expect(declarations(setup(GeminiLiveOptions(thinkingLevel: "minimal"))).allSatisfy { $0["behavior"] == .string("BLOCKING") })
    }

    @Test func aResumedSetupCarriesTheHandleAndVocabularyIsCapped() {
        let words = (1...130).map { "word\($0)" } + ["  ", ""]
        let s = setup(GeminiLiveOptions(model: "models/gemini-4-live", vocabulary: words), handle: "handle-7")
        #expect(s["model"] == .string("models/gemini-4-live"))
        #expect(s["sessionResumption"] == .object(["handle": .string("handle-7")]))
        guard case .array(let vocabulary)? = s["inputAudioTranscription"]?.objectValue?["customVocabulary"] else {
            Issue.record("no vocabulary")
            return
        }
        #expect(vocabulary.count == 100)
        #expect(vocabulary.first == .string("word1"))
    }

    @Test func clientMessagesUseTheDocumentedFields() {
        let pcm = Data([1, 2, 3, 4])
        #expect(
            GeminiLiveSetup.encode(GeminiLiveSetup.audio(pcm, rate: 16_000))
                == "{\"realtimeInput\":{\"audio\":{\"data\":\"AQIDBA==\",\"mimeType\":\"audio/pcm;rate=16000\"}}}")
        #expect(GeminiLiveSetup.encode(GeminiLiveSetup.audioStreamEnd) == "{\"realtimeInput\":{\"audioStreamEnd\":true}}")
        #expect(GeminiLiveSetup.encode(GeminiLiveSetup.text("hi")) == "{\"realtimeInput\":{\"text\":\"hi\"}}")
        let video = GeminiLiveSetup.encode(GeminiLiveSetup.video(Data([0xFF, 0xD8, 0xFF])))
        #expect(video == "{\"realtimeInput\":{\"video\":{\"data\":\"/9j/\",\"mimeType\":\"image/jpeg\"}}}")
        let response = GeminiLiveSetup.toolResponse(id: "c1", name: "act", result: .object(["ok": .bool(true)]))
        #expect(
            GeminiLiveSetup.encode(response)
                == "{\"toolResponse\":{\"functionResponses\":[{\"id\":\"c1\",\"name\":\"act\",\"response\":{\"ok\":true}}]}}")
    }

    // MARK: audio framing

    @Test func audioIsCutInto40MillisecondPieces() {
        var framer = GeminiPCMFramer(sampleRate: 16_000, milliseconds: 40)
        #expect(framer.chunkBytes == 1280)
        let audio = Data((0..<3001).map { UInt8($0 % 251) })
        let pieces = framer.append(audio)
        #expect(pieces.map(\.count) == [1280, 1280])
        #expect(pieces[0] + pieces[1] == audio.prefix(2560))
        #expect(framer.buffered == 441)
        // Small pieces add up to a full one.
        var more: [Data] = []
        for _ in 0..<4 { more += framer.append(Data(repeating: 7, count: 210)) }
        #expect(more.map(\.count) == [1280])
        #expect(framer.buffered == 1)
        // A pause sends the whole samples left; half a sample is dropped.
        _ = framer.append(Data(repeating: 9, count: 100))
        #expect(framer.flush()?.count == 100)
        #expect(framer.buffered == 0)
        #expect(framer.flush() == nil)
    }

    // MARK: reading server messages

    func read(_ sample: String) throws -> [GeminiServerMessage] {
        try geminiLiveSample(sample).map { try GeminiLiveDecoder.decode(.text($0)) }
    }

    func events(_ messages: [GeminiServerMessage]) -> [LiveEvent] {
        messages.flatMap(\.items).compactMap { if case .event(let e) = $0 { e } else { nil } }
    }

    @Test func aSpokenTurnBecomesTranscriptsAudioAndUsage() throws {
        let messages = try read("turn-audio")
        #expect(messages.first?.setupComplete == true)
        let e = events(messages)
        let audio = e.compactMap { if case .modelAudio(let pcm, let rate) = $0 { (pcm.count, rate) } else { nil } }
        // The 4-byte all-zero leading chunk is dropped; the thought part is skipped.
        #expect(audio.map(\.0) == [960, 480])
        #expect(audio.allSatisfy { $0.1 == 24_000 })
        #expect(!e.contains(.modelTranscript("planning the reply")))
        let text = e.filter { if case .modelAudio = $0 { false } else { true } }
        #expect(
            text == [
                .userSpeaking(true), .userTranscript("Open the ", final: false), .userTranscript("settings 设置", final: false),
                .userSpeaking(false), .modelTranscript("Opening settings."), .turnComplete,
                .usage(LiveUsage(inputText: 400, inputAudio: 500, inputImage: 300, outputText: 17, outputAudio: 80)),
            ])
    }

    @Test func anInterruptedTurnDropsTheTailAndCancelsCalls() throws {
        let items = try read("interrupted").flatMap(\.items)
        #expect(
            items == [
                .event(.modelAudio(try #require(Data(base64Encoded: Self.firstChunk)), sampleRate: 24_000)),
                .event(.modelTranscript("I will open the")), .event(.interrupted),
                .cancelled(["function-call-1001"]), .event(.turnComplete),
            ])
    }

    static var firstChunk: String {
        let line = (try? geminiLiveSample("interrupted").first) ?? ""
        let value = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8))
        guard case .object(let m)? = value, case .object(let c)? = m["serverContent"], case .object(let t)? = c["modelTurn"],
            case .array(let parts)? = t["parts"], case .object(let p)? = parts.first, case .object(let i)? = p["inlineData"],
            case .string(let data)? = i["data"]
        else { return "" }
        return data
    }

    @Test func backgroundWorkDoesNotEndTheTurn() throws {
        #expect(events(try read("background")) == [.turnComplete])
    }

    @Test func toolCallsKeepIdsNamesAndArguments() throws {
        let items = try read("tool-call").flatMap(\.items)
        #expect(items.count == 3)
        guard case .toolCall(let act, true) = items[0], case .toolCall(let find, true) = items[1],
            case .toolCall(let say, false) = items[2]
        else {
            Issue.record("unexpected items \(items)")
            return
        }
        #expect(act.id == "function-call-1001")
        #expect(act.name == "act")
        #expect(
            act.arguments
                == .object(["lines": .array([.string("click @\"Search field\""), .string("type \"weather\""), .string("press enter")])]))
        #expect(find.arguments == .object(["target": .string("发送按钮")]))
        #expect(say.name == "say")
    }

    @Test func resumptionUpdatesAndGoAwayAreRead() throws {
        let messages = try read("resumption")
        #expect(messages.map(\.handle) == ["resume-handle-A", nil, nil])
        #expect(messages.map(\.goAwayIn) == [nil, nil, 50])
    }

    @Test func aMessageThatIsNotAnObjectIsABadReply() {
        #expect(throws: ProviderError.self) { try GeminiLiveDecoder.decode(.text("[1,2]")) }
        #expect(throws: ProviderError.self) { try GeminiLiveDecoder.decode(.data(Data("not json".utf8))) }
        #expect((try? GeminiLiveDecoder.decode(.data(Data("{\"setupComplete\":{}}".utf8))))?.setupComplete == true)
    }

    @Test func closeCodesMapToRetryOrStop() {
        func verdict(_ code: Int, _ reason: String? = nil, status: Int? = nil) -> (Bool, String) {
            let v = GeminiLiveFailure.classify(WireSocketClosed(code: code, reason: reason, status: status))
            return (v.retry, v.code)
        }
        #expect(verdict(1006) == (true, "network"))
        #expect(verdict(1000) == (true, "network"))
        #expect(verdict(1008, "Session closed due to client inactivity.") == (true, "network"))
        #expect(verdict(1008, "ALREADY_EXISTS: duplicate session") == (true, "network"))
        #expect(verdict(1008, "API key not valid. Please pass a valid API key.") == (false, "unauthorized"))
        #expect(verdict(1008, "User location is not supported for the API use.") == (false, "forbidden_region"))
        #expect(verdict(1008, "models/gemini-9-live is not found for API version v1beta") == (false, "model_unavailable"))
        #expect(verdict(1007, "Invalid JSON payload received.") == (false, "unsupported"))
        #expect(verdict(1011, "RESOURCE_EXHAUSTED: rate limit") == (true, "rate_limited"))
        #expect(verdict(1011, "You exceeded your current quota. limit: 0") == (false, "quota_exceeded"))
        #expect(verdict(1011, "DEADLINE_EXCEEDED: maximum session duration") == (true, "network"))
        #expect(verdict(1011, "Internal error") == (true, "overloaded"))
        #expect(verdict(1006, status: 403) == (false, "forbidden"))
        #expect(verdict(1006, status: 401) == (false, "unauthorized"))
        #expect(GeminiLiveFailure.classify(URLError(.networkConnectionLost)).retry)
        #expect(!GeminiLiveFailure.classify(TransportRefusal.missingKey).retry)
    }
}
