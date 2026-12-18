import AppCore
import Foundation
import Testing
import TestSupport

@testable import Providers

/// The OpenAI Realtime session against a scripted server: consent and key
/// before connecting, audio and frame framing, events, tool calls handed
/// out once per call id across reconnects, reconnect timing, and closing.
@Suite struct OpenAIRealtimeBackendTests {
    static let pcm = Data([0x01, 0x00, 0xFE, 0xFF, 0x10, 0x20])

    func frame(_ seq: UInt32) -> Frame {
        Frame(
            seq: seq, jpeg: Data([0xFF, 0xD8, 0xFF, 0xE0, UInt8(seq)]), width: 4, height: 4, capturedAt: 0,
            mapping: Mapping(shotW: 4, shotH: 4, display: DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 4, heightPt: 4, scale: 1)),
            changed: nil, windowCount: nil, frontApp: nil)
    }

    /// The `function_call_output` items sent on `socket`, by call id.
    func outputs(_ socket: FakeRealtimeSocket) -> [String] {
        socket.sentObjects.compactMap { o in
            guard let item = o["item"] as? [String: Any], item["type"] as? String == "function_call_output" else { return nil }
            return item["call_id"] as? String
        }
    }

    func calls(_ socket: FakeRealtimeSocket) -> [String] {
        socket.sentObjects.compactMap { o in
            guard let item = o["item"] as? [String: Any], item["type"] as? String == "function_call" else { return nil }
            return item["call_id"] as? String
        }
    }

    // MARK: - Connecting

    @Test func connectsWithTheSavedKeyToTheRealtimeAddressAndConfiguresTheSession() async throws {
        let rig = RealtimeRig()
        try await rig.connect()
        let request = try #require(rig.wire.requests.first).urlRequest
        #expect(request.url?.absoluteString == "wss://api.openai.com/v1/realtime?model=gpt-realtime-2.1")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + RealtimeRig.key)
        #expect(request.httpMethod == "GET")
        let socket = try #require(rig.wire.socket)
        #expect(socket.sentTypes.first == "session.update")
        #expect(!rig.log.lines.contains(RealtimeRig.key))
        #expect(rig.log.lines.contains("live_connect"))
        await rig.backend.close()
    }

    @Test func withoutConsentForVoiceNothingConnects() async throws {
        let never = RealtimeRig(agreed: nil)
        await #expect(throws: TransportRefusal.consentNeeded(vendor: "openai", ConsentNeed(reason: .never, missing: OpenAIRealtimeOptions.liveContent))) {
            try await never.connect()
        }
        #expect(never.wire.requests.isEmpty)

        // Agreed for tasks only: voice is new.
        let tasksOnly = RealtimeRig(agreed: ConsentCategory.task)
        await #expect(throws: TransportRefusal.consentNeeded(vendor: "openai", ConsentNeed(reason: .newCategories, missing: [.voice]))) {
            try await tasksOnly.connect()
        }
        #expect(tasksOnly.wire.requests.isEmpty)
        await #expect(throws: RealtimeSessionError.notConnected) { try await tasksOnly.backend.send(audio: Self.pcm) }
    }

    @Test func withoutAKeyNothingConnects() async throws {
        let rig = RealtimeRig(key: nil)
        await #expect(throws: TransportRefusal.missingKey) { try await rig.connect() }
        #expect(rig.wire.requests.isEmpty)
    }

    @Test func aRefusedHandshakeIsAProviderError() async throws {
        let rig = RealtimeRig([.refuse(401)])
        let error = await #expect(throws: ProviderError.self) { try await rig.connect() }
        #expect(error?.kind == .unauthorized)
        #expect(error?.requestID == "req_test")
    }

    @Test func aRejectedSessionConfigurationFailsTheConnectAndClosesTheSocket() async throws {
        let rig = RealtimeRig([.rejectSession("model_not_found")])
        let error = await #expect(throws: ProviderError.self) { try await rig.connect() }
        #expect(error?.kind == .modelUnavailable)
        #expect(rig.wire.socket?.closedByClient == true)
    }

    // MARK: - Input

    @Test func audioGoesAsBase64PCMAndHalfSamplesAreRefused() async throws {
        let rig = RealtimeRig()
        try await rig.connect()
        try await rig.backend.send(audio: Self.pcm)
        await #expect(throws: RealtimeSessionError.badAudio) { try await rig.backend.send(audio: Data([1, 2, 3])) }
        let socket = try #require(rig.wire.socket)
        let append = try #require(socket.sentObjects.first { $0["type"] as? String == "input_audio_buffer.append" })
        #expect(Data(base64Encoded: append["audio"] as? String ?? "") == Self.pcm)
        #expect(socket.sentTypes.filter { $0 == "input_audio_buffer.append" }.count == 1)
        #expect(rig.backend.limits.audioSampleRate == 24_000)
        await rig.backend.close()
    }

    @Test func framesArePacedAndOnlyTheNewestTwoImagesStay() async throws {
        let rig = RealtimeRig()
        try await rig.connect()
        let socket = try #require(rig.wire.socket)
        try await rig.backend.send(frame: frame(1), note: "Screen at start.")
        rig.clock.advance(by: 1)
        try await rig.backend.send(frame: frame(2), note: nil)  // too soon: 0.5 frames per second
        rig.clock.advance(by: 1)
        try await rig.backend.send(frame: frame(3), note: nil)
        rig.clock.advance(by: 2)
        try await rig.backend.send(frame: frame(4), note: nil)
        let images = socket.sentObjects.compactMap { ($0["item"] as? [String: Any])?["id"] as? String }
        #expect(images == ["img_1", "img_2", "img_3"])
        let deleted = socket.sentObjects.filter { $0["type"] as? String == "conversation.item.delete" }.map { $0["item_id"] as? String }
        #expect(deleted == ["img_1"])
        #expect(await rig.backend.framesSent == 3)
        #expect(await rig.backend.framesDropped == 1)
        await rig.backend.close()
    }

    @Test func withoutScreenConsentNoFrameIsSent() async throws {
        let voiceOnly: Set<ConsentCategory> = [.voice, .requestText]
        let rig = RealtimeRig(agreed: voiceOnly, options: { $0.carries = voiceOnly })
        try await rig.connect()
        await #expect(throws: TransportRefusal.undeclaredImage) { try await rig.backend.send(frame: frame(1), note: nil) }
        #expect(rig.wire.socket?.sentTypes == ["session.update"])
        await rig.backend.close()
    }

    @Test func typedTextAsksForAnAnswer() async throws {
        let rig = RealtimeRig()
        try await rig.connect()
        try await rig.backend.send(text: "open the second result")
        let socket = try #require(rig.wire.socket)
        #expect(socket.sentTypes == ["session.update", "conversation.item.create", "response.create"])
        await rig.backend.close()
    }

    // MARK: - Events

    @Test func serverEventsBecomeLiveEvents() async throws {
        let rig = RealtimeRig()
        let reader = EventReader(rig.backend.events)
        try await rig.connect()
        let socket = try #require(rig.wire.socket)
        for e in [
            RealtimeSamples.userDelta, RealtimeSamples.userDone, RealtimeSamples.speechStopped, RealtimeSamples.responseCreated,
            RealtimeSamples.audioDelta(Self.pcm), RealtimeSamples.transcriptDelta("Opening"), RealtimeSamples.errorEvent,
            RealtimeSamples.rateLimits, RealtimeSamples.responseDone(),
        ] { socket.push(e) }
        let events = await reader.until { $0 == .turnComplete }
        #expect(
            events == [
                .userTranscript("open the", final: false), .userTranscript("open the second result", final: true),
                .userSpeaking(false), .audio(Self.pcm), .modelTranscript("Opening"), .warning(code: "item_delete_invalid_item_id"),
                .usage(LiveUsage(inputText: 100, inputAudio: 60, inputImage: 40, outputText: 20, outputAudio: 60)), .turnComplete,
            ])
        await rig.backend.close()
    }

    @Test func talkingOverTheModelDropsTheRestOfItsVoiceAtOnce() async throws {
        let rig = RealtimeRig()
        let reader = EventReader(rig.backend.events)
        try await rig.connect()
        let socket = try #require(rig.wire.socket)
        let later = Data([9, 9])
        for e in [
            RealtimeSamples.responseCreated, RealtimeSamples.audioDelta(Self.pcm), RealtimeSamples.speechStarted,
            RealtimeSamples.audioDelta(later), RealtimeSamples.transcriptDelta("late"), RealtimeSamples.responseDone(status: "cancelled"),
            RealtimeSamples.responseCreated.replacingOccurrences(of: "resp_1", with: "resp_2"),
            RealtimeSamples.audioDelta(later, response: "resp_2"),
        ] { socket.push(e) }
        let events = await reader.until { $0 == .audio(later) }
        #expect(
            events == [
                .audio(Self.pcm), .userSpeaking(true), .interrupted,
                .usage(LiveUsage(inputText: 100, inputAudio: 60, inputImage: 40, outputText: 20, outputAudio: 60)), .turnComplete,
                .audio(later),
            ])
        await rig.backend.close()
    }

    @Test func cancellingTheReplyTellsTheServerAndStopsItsVoice() async throws {
        let rig = RealtimeRig()
        let reader = EventReader(rig.backend.events)
        try await rig.connect()
        let socket = try #require(rig.wire.socket)
        socket.push(RealtimeSamples.responseCreated)
        socket.push(RealtimeSamples.audioDelta(Self.pcm))
        #expect(await reader.next() == .audio(Self.pcm))
        await rig.backend.cancelReply()
        #expect(socket.sentTypes.last == "response.cancel")
        socket.push(RealtimeSamples.audioDelta(Data([7, 7])))
        socket.push(RealtimeSamples.speechStopped)
        #expect(await reader.next() == .userSpeaking(false), "no voice of the cancelled reply")
        await rig.backend.close()
    }

    // MARK: - Tool calls

    @Test func aToolCallIsHandedOutOnceAndAnsweredOnce() async throws {
        let rig = RealtimeRig()
        let reader = EventReader(rig.backend.events)
        try await rig.connect()
        let socket = try #require(rig.wire.socket)
        socket.push(functionCallDone(callID: "call_1"))
        let event = await reader.next()
        guard case .toolCall(let call) = event else {
            Issue.record("expected a tool call, got \(String(describing: event))")
            return
        }
        #expect(call.id == "call_1")
        #expect(call.name == "act")
        #expect(call.arguments == .object(["lines": .array([.string(#"click @"Send""#)])]))
        // The same call again, while it runs: not handed out again.
        socket.push(functionCallDone(callID: "call_1"))
        socket.push(RealtimeSamples.speechStopped)
        #expect(await reader.next() == .userSpeaking(false))

        try await rig.backend.reply(to: call, .object(["ok": .bool(true)]))
        try await rig.backend.reply(to: call, .object(["ok": .bool(false)]))
        #expect(outputs(socket) == ["call_1"])
        #expect(socket.sentTypes.suffix(2) == ["conversation.item.create", "response.create"])
        let output = try #require(socket.sentObjects.first { ($0["item"] as? [String: Any])?["type"] as? String == "function_call_output" })
        #expect((output["item"] as? [String: Any])?["output"] as? String == #"{"ok":true}"#)
        // Once more after the answer: still not run; the answer is already there.
        socket.push(functionCallDone(callID: "call_1"))
        socket.push(RealtimeSamples.speechStopped)
        #expect(await reader.next() == .userSpeaking(false))
        #expect(outputs(socket) == ["call_1"])
        await rig.backend.close()
    }

    @Test func aCallThatRanIsNotRunAgainAfterAReconnect() async throws {
        let rig = RealtimeRig([.accept, .accept])
        let reader = EventReader(rig.backend.events)
        try await rig.connect()
        let first = try #require(rig.wire.socket)
        first.push(RealtimeSamples.userDone)
        first.push(functionCallDone(callID: "call_1"))
        guard case .toolCall(let call) = await reader.until({ if case .toolCall = $0 { true } else { false } }).last else {
            Issue.record("no tool call")
            return
        }
        try await rig.backend.reply(to: call, .object(["ok": .bool(true)]))

        first.drop()
        #expect(await reader.next() == .reconnecting(attempt: 1))
        #expect(await rig.clock.waitForSleepers(1))
        rig.clock.advance(by: 1)
        #expect(await reader.next() == .resumed)
        #expect(rig.wire.connections.count == 2)
        let second = try #require(rig.wire.socket)
        // The conversation went back as what it was: the user's words, the
        // call and its output, so the model knows the click happened.
        #expect(second.sentTypes == ["session.update", "conversation.item.create", "conversation.item.create", "conversation.item.create"])
        #expect(calls(second) == ["call_1"])
        #expect(outputs(second) == ["call_1"])
        #expect((second.sentObjects[1]["item"] as? [String: Any])?["role"] as? String == "user")

        // The server sends the same call again: it does not run again.
        second.push(functionCallDone(callID: "call_1"))
        second.push(RealtimeSamples.speechStopped)
        #expect(await reader.next() == .userSpeaking(false))
        #expect(outputs(second) == ["call_1"])
        #expect(await rig.backend.reconnects == 1)
        await rig.backend.close()
    }

    @Test func aCallRunningAcrossADropIsAnsweredInTheNewSessionOnce() async throws {
        let rig = RealtimeRig([.accept, .accept])
        let reader = EventReader(rig.backend.events)
        try await rig.connect()
        let first = try #require(rig.wire.socket)
        first.push(functionCallDone(callID: "call_2"))
        guard case .toolCall(let call) = await reader.next() else {
            Issue.record("no tool call")
            return
        }
        first.drop()
        #expect(await reader.next() == .reconnecting(attempt: 1))
        // The click finishes while the connection is down: kept for later.
        try await rig.backend.reply(to: call, .object(["ok": .bool(true)]))
        #expect(outputs(first).isEmpty)
        #expect(await rig.clock.waitForSleepers(1))
        rig.clock.advance(by: 1)
        #expect(await reader.next() == .resumed)
        let second = try #require(rig.wire.socket)
        #expect(await second.waitForSent("response.create"))
        #expect(calls(second) == ["call_2"])
        #expect(outputs(second) == ["call_2"], "answered exactly once, after its call")
        #expect(second.sentTypes.last == "response.create")
        second.push(functionCallDone(callID: "call_2"))
        second.push(RealtimeSamples.speechStopped)
        #expect(await reader.next() == .userSpeaking(false))
        await rig.backend.close()
    }

    // MARK: - Reconnecting

    @Test func reconnectsAfterOneTwoAndFourSecondsThenGivesUp() async throws {
        let rig = RealtimeRig([.accept, .fail(URLError(.notConnectedToInternet)), .fail(URLError(.timedOut)), .refuse(503)])
        let reader = EventReader(rig.backend.events)
        try await rig.connect()
        rig.wire.socket?.drop()
        for (attempt, delay) in [(1, 1.0), (2, 2.0), (3, 4.0)] {
            #expect(await reader.next() == .reconnecting(attempt: attempt))
            #expect(await rig.clock.waitForSleepers(1))
            rig.clock.advance(by: delay - 0.01)
            #expect(rig.wire.requests.count == attempt, "not before \(delay) s")
            rig.clock.advance(by: 0.01)
            #expect(await realTimeUntil { rig.wire.requests.count == attempt + 1 })
        }
        #expect(await reader.next() == nil)
        #expect((reader.error as? ProviderError)?.kind == .overloaded)
        #expect(rig.clock.now() == 7)
        await #expect(throws: RealtimeSessionError.closed) { try await rig.backend.send(audio: Self.pcm) }
    }

    @Test func aRefusedKeyDuringReconnectEndsTheSessionWithoutMoreTries() async throws {
        let rig = RealtimeRig([.accept, .refuse(401)])
        let reader = EventReader(rig.backend.events)
        try await rig.connect()
        rig.wire.socket?.drop()
        #expect(await reader.next() == .reconnecting(attempt: 1))
        #expect(await rig.clock.waitForSleepers(1))
        rig.clock.advance(by: 1)
        #expect(await reader.next() == nil)
        #expect((reader.error as? ProviderError)?.kind == .unauthorized)
        #expect(rig.wire.requests.count == 2)
        #expect(rig.clock.sleeperCount == 0)
    }

    @Test func nothingIsSentWhileReconnecting() async throws {
        let rig = RealtimeRig([.accept, .accept])
        let reader = EventReader(rig.backend.events)
        try await rig.connect()
        let first = try #require(rig.wire.socket)
        first.drop()
        #expect(await reader.next() == .reconnecting(attempt: 1))
        try await rig.backend.send(audio: Self.pcm)
        try await rig.backend.send(frame: frame(1), note: nil)
        try await rig.backend.send(text: "are you there")
        #expect(first.sentTypes == ["session.update"])
        #expect(await rig.clock.waitForSleepers(1))
        rig.clock.advance(by: 1)
        #expect(await reader.next() == .resumed)
        let second = try #require(rig.wire.socket)
        #expect(await second.waitForSent("response.create"))
        // Audio and frames of the gap are gone; the typed text is not.
        #expect(second.sentTypes == ["session.update", "conversation.item.create", "response.create"])
        await rig.backend.close()
    }

    // MARK: - Ending

    @Test func closingStopsAWaitingReconnectAtOnce() async throws {
        let rig = RealtimeRig([.accept, .accept])
        let reader = EventReader(rig.backend.events)
        try await rig.connect()
        rig.wire.socket?.drop()
        #expect(await reader.next() == .reconnecting(attempt: 1))
        #expect(await rig.clock.waitForSleepers(1))
        await rig.backend.close()
        #expect(await reader.next() == nil)
        #expect(reader.error == nil, "closing is not an error")
        #expect(await realTimeUntil { rig.clock.sleeperCount == 0 })
        rig.clock.advance(by: 10)
        try await Task.sleep(for: .milliseconds(20))
        #expect(rig.wire.requests.count == 1, "no reconnect after close")
    }

    @Test func closingStopsAConnectThatIsWaitingForTheServer() async throws {
        let rig = RealtimeRig([.stall])
        let connecting = Task { try await rig.connect() }
        #expect(await realTimeUntil { rig.wire.socket?.sentTypes == ["session.update"] })
        await rig.backend.close()
        let result = await connecting.result
        #expect(throws: RealtimeSessionError.closed) { try result.get() }
        #expect(rig.wire.socket?.closedByClient == true)
    }

    @Test func aServerThatNeverConfirmsTheSessionTimesOut() async throws {
        let rig = RealtimeRig([.stall])
        let connecting = Task { try await rig.connect() }
        #expect(await realTimeUntil { rig.wire.socket?.sentTypes == ["session.update"] })
        #expect(await rig.clock.waitForSleepers(1))
        rig.clock.advance(by: 14.9)
        #expect(rig.clock.sleeperCount == 1, "still waiting before 15 s")
        rig.clock.advance(by: 0.1)
        let result = await connecting.result
        #expect(throws: ProviderError(.network, code: "session_setup_timeout")) { try result.get() }
        #expect(rig.wire.socket?.closedByClient == true)
        #expect(rig.clock.sleeperCount == 0)
    }

    @Test func aReconnectThatStallsCountsAsAFailedAttempt() async throws {
        let rig = RealtimeRig([.accept, .stall, .accept])
        let reader = EventReader(rig.backend.events)
        try await rig.connect()
        rig.wire.socket?.drop()
        #expect(await reader.next() == .reconnecting(attempt: 1))
        #expect(await rig.clock.waitForSleepers(1))
        rig.clock.advance(by: 1)
        #expect(await realTimeUntil { rig.wire.connections.count == 2 })
        #expect(await rig.clock.waitForSleepers(1))
        rig.clock.advance(by: 15)
        #expect(await reader.next() == .reconnecting(attempt: 2))
        #expect(await rig.clock.waitForSleepers(1))
        rig.clock.advance(by: 2)
        #expect(await reader.next() == .resumed)
        #expect(rig.wire.connections.count == 3)
        await rig.backend.close()
    }

    @Test func closingEndsTheSessionAndRefusesFurtherInput() async throws {
        let rig = RealtimeRig()
        let reader = EventReader(rig.backend.events)
        try await rig.connect()
        let socket = try #require(rig.wire.socket)
        await rig.backend.close()
        #expect(socket.closedByClient)
        socket.push(RealtimeSamples.audioDelta(Self.pcm))
        #expect(await reader.next() == nil)
        #expect(reader.error == nil)
        await #expect(throws: RealtimeSessionError.closed) { try await rig.backend.send(audio: Self.pcm) }
        await #expect(throws: RealtimeSessionError.closed) { try await rig.connect() }
        #expect(rig.wire.requests.count == 1)
    }

    @Test func withdrawingTheConsentEndsTheSession() async throws {
        let rig = RealtimeRig()
        let reader = EventReader(rig.backend.events)
        try await rig.connect()
        let socket = try #require(rig.wire.socket)
        rig.consents.revoke(vendor: "openai")
        await #expect(throws: TransportRefusal.self) { try await rig.backend.send(audio: Self.pcm) }
        #expect(socket.sentTypes == ["session.update"])
        #expect(socket.closedByClient)
        #expect(await reader.next() == nil)
        #expect(reader.error is TransportRefusal)
        #expect(rig.wire.requests.count == 1, "no reconnect without consent")
    }
}
