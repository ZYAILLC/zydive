import AppCore
import Foundation
import Testing
import TestSupport

@testable import Providers

/// The Gemini Live backend against an in-memory socket: the consent and
/// key gate, audio and frame pacing, the sample turn, tool calls, resuming
/// after a drop without running a call twice, and closing at once.
@Suite struct GeminiLiveBackendTests {
    // MARK: gate

    @Test func theSocketOpensThroughTheTransportWithTheKeyInAHeader() async throws {
        let rig = try GeminiLiveRig()
        try await rig.connect()
        let request = try #require(rig.wire.requests.first).urlRequest
        #expect(
            request.url?.absoluteString
                == "https://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")
        #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == geminiTestKey)
        #expect(!(request.url?.absoluteString.contains(geminiTestKey) ?? true), "the key never goes in the address")
        let socket = try #require(await rig.wire.socket(0))
        let setup = try #require(socket.sent("setup").first?.objectValue)
        #expect(setup["model"] == .string("models/gemini-live-1"))
        #expect(socket.sent.count == 1, "nothing but the setup before input")
        #expect(rig.backend.consentScope.categories.contains(.voice))
        #expect(rig.backend.consentScope.address.normalized == "https://generativelanguage.googleapis.com/ws")
        await rig.backend.close()
    }

    @Test func withoutConsentNothingIsOpened() async throws {
        let rig = try GeminiLiveRig(agreed: false)
        // Agreeing to the REST address does not cover the realtime one.
        rig.consents.grant(ConsentScope(vendor: "gemini", address: vendor("gemini").baseURL!, categories: GeminiLiveSetup.carries))
        await #expect(throws: TransportRefusal.self) { try await rig.connect() }
        #expect(rig.wire.requests.isEmpty)
        #expect(await rig.log.untilEnded())
        #expect(rig.log.error is TransportRefusal)
    }

    @Test func withoutAKeyNothingIsOpened() async throws {
        let rig = try GeminiLiveRig(key: nil)
        await #expect(throws: TransportRefusal.missingKey) { try await rig.connect() }
        #expect(rig.wire.requests.isEmpty)
    }

    @Test func withdrawingConsentStopsTheSessionBeforeTheNextMessage() async throws {
        let rig = try GeminiLiveRig()
        try await rig.connect()
        let socket = try #require(await rig.wire.socket(0))
        rig.consents.revoke(vendor: "gemini")
        try await rig.backend.send(text: "open mail")
        #expect(await rig.log.untilEnded())
        #expect(rig.log.error is TransportRefusal)
        #expect(socket.isClosed)
        #expect(socket.sent("realtimeInput").isEmpty, "the text was not sent")
        await #expect(throws: GeminiLiveError.closed) { try await rig.backend.send(text: "again") }
    }

    // MARK: input

    @Test func audioGoesOutIn40MillisecondPiecesAt16kHz() async throws {
        let rig = try GeminiLiveRig()
        try await rig.connect()
        let socket = try #require(await rig.wire.socket(0))
        let audio = Data((0..<3000).map { UInt8($0 % 200) })
        try await rig.backend.send(audio: audio)
        try await rig.backend.endAudio()
        let inputs = socket.sent("realtimeInput").compactMap(\.objectValue)
        let pieces = inputs.compactMap { $0["audio"]?.objectValue }
        #expect(pieces.count == 3)
        #expect(pieces.allSatisfy { $0["mimeType"] == .string("audio/pcm;rate=16000") })
        let decoded = pieces.compactMap { p -> Data? in
            if case .string(let b64)? = p["data"] { Data(base64Encoded: b64) } else { nil }
        }
        #expect(decoded.map(\.count) == [1280, 1280, 440])
        #expect(decoded.reduce(Data(), +) == audio)
        #expect(inputs.last == ["audioStreamEnd": .bool(true)])
        #expect(await rig.backend.stats.audioBytesSent == 3000)
        await rig.backend.close()
    }

    @Test func framesGoAtMostOncePerSecond() async throws {
        let rig = try GeminiLiveRig()
        try await rig.connect()
        let socket = try #require(await rig.wire.socket(0))
        try await rig.backend.send(frame: geminiFrame(seq: 1), note: "first")
        rig.clock.advance(by: 0.5)
        try await rig.backend.send(frame: geminiFrame(seq: 2), note: nil)
        rig.clock.advance(by: 0.5)
        try await rig.backend.send(frame: geminiFrame(seq: 3), note: nil)
        let videos = socket.sent("realtimeInput").compactMap { $0.objectValue?["video"]?.objectValue }
        #expect(videos.count == 2)
        #expect(videos.allSatisfy { $0["mimeType"] == .string("image/jpeg") && $0["data"] == .string("/9j/4AAQ") })
        // The note is not sent: it would start a user turn.
        #expect(!socket.sentText.contains { $0.contains("first") })
        let stats = await rig.backend.stats
        #expect(stats.framesSent == 2)
        #expect(stats.framesDropped == 1)
        await rig.backend.close()
    }

    @Test func inputBeforeConnectingIsRefused() async throws {
        let rig = try GeminiLiveRig()
        await #expect(throws: GeminiLiveError.notConnected) { try await rig.backend.send(audio: Data(count: 8)) }
        await #expect(throws: GeminiLiveError.notConnected) { try await rig.backend.send(text: "hi") }
    }

    // MARK: output

    @Test func theSampleTurnArrivesAsEvents() async throws {
        let rig = try GeminiLiveRig()
        try await rig.connect()
        let socket = try #require(await rig.wire.socket(0))
        for line in try geminiLiveSample("turn-audio").dropFirst() { socket.serve(line) }
        #expect(await rig.log.until { $0.contains { if case .usage = $0 { true } else { false } } })
        let events = rig.log.events
        #expect(events.first == .userSpeaking(true))
        #expect(events.filter { if case .modelAudio = $0 { true } else { false } }.count == 2)
        #expect(events.contains(.modelTranscript("Opening settings.")))
        #expect(events.contains(.turnComplete))
        await rig.backend.close()
        #expect(await rig.log.untilEnded())
        #expect(rig.log.error == nil, "closing ends the events normally")
    }

    @Test func aToolCallIsAnsweredById() async throws {
        let rig = try GeminiLiveRig()
        try await rig.connect()
        let socket = try #require(await rig.wire.socket(0))
        for line in try geminiLiveSample("tool-call") { socket.serve(line) }
        #expect(await rig.log.until { $0.count == 3 })
        let calls = rig.log.toolCalls
        #expect(calls.map(\.name) == ["act", "find", "say"])
        try await rig.backend.reply(to: calls[0], .object(["ok": .bool(true), "done": .number(3)]))
        try await rig.backend.reply(to: calls[1], .string("found t1"))
        try await rig.backend.reply(to: calls[2], .object(["ok": .bool(true)]))
        let responses = socket.sent("toolResponse").compactMap { r -> [String: JSONValue]? in
            guard case .array(let list)? = r.objectValue?["functionResponses"] else { return nil }
            return list.first?.objectValue
        }
        #expect(responses.count == 3)
        #expect(responses[0] == ["id": .string("function-call-1001"), "name": .string("act"), "response": .object(["ok": .bool(true), "done": .number(3)])])
        #expect(responses[1]["response"] == .object(["result": .string("found t1")]), "results are always objects")
        #expect(responses[2]["id"] == nil, "a call sent without an id is answered by name")
        await rig.backend.close()
    }

    @Test func aCancelledCallIsReportedAndItsAnswerNotSent() async throws {
        let rig = try GeminiLiveRig()
        try await rig.connect()
        let socket = try #require(await rig.wire.socket(0))
        socket.serve(geminiToolCall(id: "function-call-1001", name: "act", args: "{\"lines\":[\"press enter\"]}"))
        for line in try geminiLiveSample("interrupted") { socket.serve(line) }
        #expect(await rig.log.until { $0.contains(.toolCallsCancelled(["function-call-1001"])) })
        #expect(rig.log.events.contains(.interrupted))
        #expect(!rig.log.events.contains(.modelTranscript(" menu now")))
        try await rig.backend.reply(to: rig.log.toolCalls[0], .object(["ok": .bool(false), "error": .string("stopped")]))
        #expect(socket.sent("toolResponse").isEmpty)
        await rig.backend.close()
    }

    // MARK: reconnecting

    @Test func aDroppedSessionResumesAndNoCallRunsTwice() async throws {
        let rig = try GeminiLiveRig()
        try await rig.connect()
        let first = try #require(await rig.wire.socket(0))
        first.serve("{\"sessionResumptionUpdate\":{\"newHandle\":\"handle-A\",\"resumable\":true}}")
        first.serve(geminiToolCall(id: "call-X", name: "act", args: "{\"lines\":[\"click @\\\"Send\\\"\"]}"))
        #expect(await rig.log.until { $0.count == 1 })
        let call = try #require(rig.log.toolCalls.first)

        // The connection breaks while the click runs.
        first.drop(code: 1006)
        #expect(await rig.log.until { $0.contains(.reconnecting(attempt: 1)) })
        // Nothing is sent while reconnecting; audio is dropped.
        try await rig.backend.send(audio: Data(count: 1280))
        #expect(await rig.clock.waitForSleepers(1))
        rig.clock.advance(by: 1)
        #expect(await rig.log.until { $0.contains(.reconnected(resumed: true)) })
        let second = try #require(await rig.wire.socket(1))
        let setup = try #require(second.sent("setup").first?.objectValue)
        #expect(setup["sessionResumption"] == .object(["handle": .string("handle-A")]))

        // The resumed session delivers the same id again, and also asks for
        // the same click under a new id: neither runs.
        second.serve(geminiToolCall(id: "call-X", name: "act", args: "{\"lines\":[\"click @\\\"Send\\\"\"]}"))
        second.serve(geminiToolCall(id: "call-Y", name: "act", args: "{\"lines\":[\"click @\\\"Send\\\"\"]}"))
        second.serve("{\"serverContent\":{\"turnComplete\":true}}")
        #expect(await rig.log.until { $0.contains(.turnComplete) })
        #expect(rig.log.toolCalls.count == 1, "the click ran once")
        #expect(await rig.backend.stats.repeatedCalls == 2)

        // The click finishes: both ids the new connection knows get the answer.
        try await rig.backend.reply(to: call, .object(["ok": .bool(true)]))
        let ids = second.sent("toolResponse").compactMap { r -> JSONValue? in
            guard case .array(let list)? = r.objectValue?["functionResponses"] else { return nil }
            return list.first?.objectValue?["id"]
        }
        #expect(ids == [.string("call-X"), .string("call-Y")])
        #expect(first.sent("toolResponse").isEmpty)
        #expect(await rig.backend.stats.reconnects == 1)
        #expect(await rig.backend.stats.audioBytesDropped == 1280)
        await rig.backend.close()
    }

    @Test func aResultForACallTheNewConnectionDoesNotKnowIsToldAsText() async throws {
        let rig = try GeminiLiveRig()
        try await rig.connect()
        let first = try #require(await rig.wire.socket(0))
        first.serve(geminiToolCall(id: "call-1", name: "find", args: "{\"target\":\"Send button\"}"))
        #expect(await rig.log.until { $0.count == 1 })
        first.drop(code: 1011, reason: "Internal error")
        #expect(await rig.log.until { $0.contains(.reconnecting(attempt: 1)) })
        // It finishes while reconnecting, and the user types meanwhile.
        try await rig.backend.reply(to: rig.log.toolCalls[0], .object(["found": .bool(true), "ref": .string("t1")]))
        try await rig.backend.send(text: "then open it")
        #expect(await rig.clock.waitForSleepers(1))
        rig.clock.advance(by: 1)
        #expect(await rig.log.until { $0.contains(.reconnected(resumed: false)) })
        let second = try #require(await rig.wire.socket(1))
        #expect(await realTimeUntil { second.sent("realtimeInput").count == 2 })
        let texts = second.sent("realtimeInput").compactMap { $0.objectValue?["text"] }
        #expect(texts.count == 2)
        if case .string(let note)? = texts.first {
            #expect(note.contains("find call already ran"))
            #expect(note.contains("\"ref\":\"t1\""))
        }
        #expect(texts.last == .string("then open it"))
        #expect(second.sent("toolResponse").isEmpty, "the old id is unknown on the new connection")
        await rig.backend.close()
    }

    @Test func goAwayMovesToANewConnectionAtOnce() async throws {
        let rig = try GeminiLiveRig()
        try await rig.connect()
        let first = try #require(await rig.wire.socket(0))
        for line in try geminiLiveSample("resumption") { first.serve(line) }
        #expect(await rig.log.until { $0.contains(.reconnected(resumed: true)) })
        #expect(rig.log.events.contains(.reconnecting(attempt: 0)))
        #expect(first.closedWith == 1000, "the old connection is closed before the new one uses the handle")
        let second = try #require(await rig.wire.socket(1))
        #expect(second.sent("setup").first?.objectValue?["sessionResumption"] == .object(["handle": .string("resume-handle-A")]))
        await rig.backend.close()
    }

    @Test func reconnectingGivesUpAfterThreeTries() async throws {
        let wire = GeminiFakeSocketWire()
        let rig = try GeminiLiveRig(wire: wire)
        try await rig.connect()
        for _ in 0..<3 { wire.then(.failure(URLError(.cannotConnectToHost))) }
        try #require(await wire.socket(0)).drop(code: 1006)
        for (n, delay) in [1.0, 2.0, 4.0].enumerated() {
            #expect(await rig.log.until { $0.contains(.reconnecting(attempt: n + 1)) })
            #expect(await rig.clock.waitForSleepers(1))
            // Not before the wait is over.
            rig.clock.advance(by: delay - 0.01)
            #expect(wire.requests.count == n + 1)
            rig.clock.advance(by: 0.01)
            #expect(await realTimeUntil { wire.requests.count == n + 2 })
        }
        #expect(await rig.log.untilEnded())
        #expect((rig.log.error as? ProviderError)?.kind == .network)
        #expect(wire.requests.count == 4)
    }

    @Test func aRefusedKeyEndsTheSessionWithoutRetrying() async throws {
        let rig = try GeminiLiveRig()
        try await rig.connect()
        try #require(await rig.wire.socket(0)).drop(code: 1008, reason: "API key not valid. Please pass a valid API key.")
        #expect(await rig.log.untilEnded())
        #expect((rig.log.error as? ProviderError)?.kind == .unauthorized)
        #expect(rig.wire.requests.count == 1)
        #expect(!rig.log.events.contains { if case .reconnecting = $0 { true } else { false } })
    }

    @Test func aHandleTheServerRefusesIsDroppedAndANewSessionStarts() async throws {
        let wire = GeminiFakeSocketWire()
        let rig = try GeminiLiveRig(wire: wire)
        try await rig.connect()
        let first = try #require(await wire.socket(0))
        first.serve("{\"sessionResumptionUpdate\":{\"newHandle\":\"expired\",\"resumable\":true}}")
        let refusing = GeminiFakeSocket(answersSetup: false)
        wire.then(.success(refusing))
        // The turn after the handle shows the handle was read before the drop.
        first.serve("{\"serverContent\":{\"turnComplete\":true}}")
        #expect(await rig.log.until { $0.contains(.turnComplete) })
        first.drop(code: 1006)
        #expect(await rig.clock.waitForSleepers(1))
        rig.clock.advance(by: 1)
        #expect(await realTimeUntil { refusing.sentText.count == 1 })
        refusing.drop(code: 1007, reason: "Invalid session resumption handle")
        #expect(await rig.log.until { $0.contains(.reconnected(resumed: false)) })
        let fresh = try #require(await wire.socket(2))
        #expect(fresh.sent("setup").first?.objectValue?["sessionResumption"] == .object([:]))
        await rig.backend.close()
    }

    // MARK: closing

    @Test func closingDuringTheWaitBeforeReconnectingStopsEverything() async throws {
        let rig = try GeminiLiveRig()
        try await rig.connect()
        try #require(await rig.wire.socket(0)).drop(code: 1006)
        #expect(await rig.clock.waitForSleepers(1))
        await rig.backend.close()
        #expect(await rig.log.untilEnded())
        #expect(rig.log.error == nil)
        rig.clock.advance(by: 10)
        #expect(await realTimeUntil(seconds: 0.2) { rig.wire.requests.count > 1 } == false)
        await #expect(throws: GeminiLiveError.closed) { try await rig.backend.send(audio: Data(count: 2)) }
    }

    @Test func closingWhileConnectingReturnsAtOnce() async throws {
        let wire = GeminiFakeSocketWire([.success(GeminiFakeSocket(answersSetup: false))])
        let rig = try GeminiLiveRig(wire: wire)
        let connecting = Task { try await rig.connect() }
        let socket = try #require(await wire.socket(0))
        #expect(await realTimeUntil { socket.sentText.count == 1 })
        await rig.backend.close()
        await #expect(throws: GeminiLiveError.closed) { try await connecting.value }
        #expect(socket.closedWith == 1000)
        #expect(await rig.log.untilEnded())
    }

    @Test func closingClosesTheSocketAndEndsTheEvents() async throws {
        let rig = try GeminiLiveRig()
        try await rig.connect()
        let socket = try #require(await rig.wire.socket(0))
        await rig.backend.close()
        #expect(socket.closedWith == 1000)
        #expect(await rig.log.untilEnded())
        // A late reply after closing is dropped quietly.
        try await rig.backend.reply(to: LiveToolCall(id: "x", name: "act", arguments: .object([:])), .object([:]))
        #expect(socket.sent.count == 1)
    }

    @Test func aSetupThatNeverCompletesTimesOut() async throws {
        let wire = GeminiFakeSocketWire([.success(GeminiFakeSocket(answersSetup: false))])
        let rig = try GeminiLiveRig(wire: wire)
        let connecting = Task { try await rig.connect() }
        #expect(await rig.clock.waitForSleepers(1))
        rig.clock.advance(by: 15)
        await #expect(throws: ProviderError.self) { try await connecting.value }
        #expect(try #require(await wire.socket(0)).isClosed)
    }

    @Test func theLogNamesNoKeyAndNoContent() async throws {
        let sink = MemoryLogSink()
        let rig = try GeminiLiveRig(logSink: sink)
        try await rig.connect()
        try await rig.backend.send(text: "my secret plan")
        try #require(await rig.wire.socket(0)).drop(code: 1006)
        #expect(await rig.log.until { $0.contains(.reconnecting(attempt: 1)) })
        await rig.backend.close()
        let lines = sink.lines
        #expect(lines.contains("live_connected"))
        #expect(lines.contains("live_dropped"))
        #expect(!lines.contains(geminiTestKey))
        #expect(!lines.contains("secret plan"))
        #expect(!lines.contains("Operate"))
    }
}
