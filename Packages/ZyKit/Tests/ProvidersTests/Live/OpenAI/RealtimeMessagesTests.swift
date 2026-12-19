import AppCore
import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import Providers

/// Server event samples in the shapes of OpenAI's Realtime API reference
/// (GA interface). Synthesized from the documented fields, not recorded
/// from a live session: no key was available when they were written.
enum RealtimeSamples {
    static let sessionCreated = #"{"type":"session.created","event_id":"event_1","session":{"type":"realtime","id":"sess_1","model":"gpt-realtime-2.1"}}"#
    static let responseCreated = #"{"type":"response.created","event_id":"event_3","response":{"id":"resp_1","object":"realtime.response","status":"in_progress","output":[]}}"#
    static func audioDelta(_ pcm: Data, response: String = "resp_1") -> String {
        #"{"type":"response.output_audio.delta","event_id":"event_4","response_id":"\#(response)","item_id":"item_1","output_index":0,"content_index":0,"delta":"\#(pcm.base64EncodedString())"}"#
    }
    static func transcriptDelta(_ text: String, response: String = "resp_1") -> String {
        #"{"type":"response.output_audio_transcript.delta","event_id":"event_5","response_id":"\#(response)","item_id":"item_1","output_index":0,"content_index":0,"delta":"\#(text)"}"#
    }
    static let textDelta = #"{"type":"response.output_text.delta","event_id":"event_6","response_id":"resp_2","item_id":"item_2","output_index":0,"content_index":0,"delta":"Done."}"#
    static let userDelta = #"{"type":"conversation.item.input_audio_transcription.delta","event_id":"event_7","item_id":"item_u1","content_index":0,"delta":"open the"}"#
    static let userDone = #"{"type":"conversation.item.input_audio_transcription.completed","event_id":"event_8","item_id":"item_u1","content_index":0,"transcript":"open the second result","usage":{"type":"duration","seconds":1.2}}"#
    static let speechStarted = #"{"type":"input_audio_buffer.speech_started","event_id":"event_10","audio_start_ms":1000,"item_id":"item_u2"}"#
    static let speechStopped = #"{"type":"input_audio_buffer.speech_stopped","event_id":"event_11","audio_end_ms":2000,"item_id":"item_u2"}"#
    static let argumentsDone = #"{"type":"response.function_call_arguments.done","event_id":"event_12","response_id":"resp_1","item_id":"item_c1","output_index":0,"call_id":"call_1","name":"act","arguments":"{\"lines\":[\"press enter\"]}"}"#
    static let interruptedCall = #"{"type":"response.output_item.done","event_id":"event_13","response_id":"resp_1","output_index":0,"item":{"id":"item_c2","type":"function_call","status":"incomplete","name":"act","call_id":"call_2","arguments":"{\"lines\":[\"cli"}}"#
    static let messageItemDone = #"{"type":"response.output_item.done","event_id":"event_14","response_id":"resp_1","output_index":0,"item":{"id":"item_m","type":"message","status":"completed","role":"assistant","content":[]}}"#
    static func responseDone(_ id: String = "resp_1", status: String = "completed") -> String {
        #"{"type":"response.done","event_id":"event_15","response":{"id":"\#(id)","object":"realtime.response","status":"\#(status)","output":[],"usage":{"total_tokens":280,"input_tokens":200,"output_tokens":80,"input_token_details":{"text_tokens":100,"audio_tokens":60,"image_tokens":40,"cached_tokens":0},"output_token_details":{"text_tokens":20,"audio_tokens":60}}}}"#
    }
    static let errorEvent = #"{"type":"error","event_id":"event_16","error":{"type":"invalid_request_error","code":"item_delete_invalid_item_id","message":"Item with item_id not found: img_9","param":null,"event_id":"evt_c1"}}"#
    static let quotaError = #"{"type":"error","event_id":"event_17","error":{"type":"insufficient_quota","code":"insufficient_quota","message":"You exceeded your current quota."}}"#
    static let rateLimits = #"{"type":"rate_limits.updated","event_id":"event_18","rate_limits":[{"name":"tokens","limit":1000,"remaining":900,"reset_seconds":1}]}"#
}

@Suite struct RealtimeServerEventTests {
    @Test func audioAndTextAndTranscriptsAreRead() {
        let pcm = Data([1, 0, 2, 0, 0xFF, 0x7F])
        #expect(RealtimeServerEvent(json: RealtimeSamples.audioDelta(pcm)) == .audioDelta(responseID: "resp_1", pcm))
        #expect(RealtimeServerEvent(json: RealtimeSamples.transcriptDelta("Hi")) == .textDelta(responseID: "resp_1", "Hi"))
        #expect(RealtimeServerEvent(json: RealtimeSamples.textDelta) == .textDelta(responseID: "resp_2", "Done."))
        #expect(RealtimeServerEvent(json: RealtimeSamples.userDelta) == .userTranscriptDelta("open the"))
        #expect(RealtimeServerEvent(json: RealtimeSamples.userDone) == .userTranscriptDone("open the second result"))
        #expect(RealtimeServerEvent(json: RealtimeSamples.speechStarted) == .speechStarted)
        #expect(RealtimeServerEvent(json: RealtimeSamples.speechStopped) == .speechStopped)
        #expect(RealtimeServerEvent(json: RealtimeSamples.responseCreated) == .responseCreated(id: "resp_1"))
        #expect(RealtimeServerEvent(json: RealtimeSamples.sessionCreated) == .sessionCreated)
    }

    @Test func onlyACompletedFunctionCallItemIsACall() {
        let call = RealtimeServerEvent(json: functionCallDone(callID: "call_7"))
        #expect(
            call
                == .functionCall(
                    ToolCall(id: "call_7", name: "act", arguments: .object(["lines": .array([.string(#"click @"Send""#)])]))))
        // The arguments stream ends also for a call the user talked over.
        #expect(RealtimeServerEvent(json: RealtimeSamples.interruptedCall) == .other("response.output_item.done"))
        #expect(RealtimeServerEvent(json: RealtimeSamples.messageItemDone) == .other("response.output_item.done"))
        // The arguments-done event is not a second source of the same call.
        #expect(RealtimeServerEvent(json: RealtimeSamples.argumentsDone) == .other("response.function_call_arguments.done"))
    }

    @Test func argumentsThatAreNotAnObjectArriveRaw() {
        #expect(RealtimeServerEvent.arguments(#"{"a":1}"#) == .object(["a": .number(1)]))
        #expect(RealtimeServerEvent.arguments("") == .object([:]))
        #expect(RealtimeServerEvent.arguments(#"{"lines": ["cli"#) == .object(["_raw": .string(#"{"lines": ["cli"#)]))
        #expect(RealtimeServerEvent.arguments("[1]") == .object(["_raw": .string("[1]")]))
    }

    @Test func responseDoneCarriesStatusAndUsageByKind() {
        let usage = LiveUsage(inputText: 100, inputAudio: 60, inputImage: 40, outputText: 20, outputAudio: 60)
        #expect(RealtimeServerEvent(json: RealtimeSamples.responseDone()) == .responseDone(id: "resp_1", status: "completed", usage: usage))
        #expect(
            RealtimeServerEvent(json: RealtimeSamples.responseDone("resp_3", status: "cancelled"))
                == .responseDone(id: "resp_3", status: "cancelled", usage: usage))
        // Totals only: counted as text.
        #expect(RealtimeServerEvent.usage(["input_tokens": 7, "output_tokens": 3]) == LiveUsage(inputText: 7, outputText: 3))
    }

    @Test func errorsAreProviderErrorsWithTheirCode() throws {
        guard case .error(let e) = RealtimeServerEvent(json: RealtimeSamples.errorEvent) else {
            Issue.record("not an error")
            return
        }
        #expect(e.code == "item_delete_invalid_item_id")
        guard case .error(let quota) = RealtimeServerEvent(json: RealtimeSamples.quotaError) else {
            Issue.record("not an error")
            return
        }
        #expect(quota.kind == .quotaExceeded)
    }

    @Test func otherAndBrokenEventsAreNotGuessed() {
        #expect(RealtimeServerEvent(json: RealtimeSamples.rateLimits) == .other("rate_limits.updated"))
        #expect(RealtimeServerEvent(json: "not json") == .unreadable)
        #expect(RealtimeServerEvent(json: #"{"no":"type"}"#) == .unreadable)
        #expect(RealtimeServerEvent(json: #"{"type":"response.output_audio.delta","delta":"%%%"}"#) == .unreadable)
    }
}

@Suite struct RealtimeClientEventTests {
    static func object(_ text: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    // MARK: Qwen

    @Test func qwenSessionUpdateFollowsItsOwnShape() throws {
        var options = OpenAIRealtimeOptions.qwen(model: "qwen3.8-omni-flash-realtime")
        options.speak = false
        let o = try Self.object(RealtimeClientEvent.sessionUpdate(instructions: "Be brief.", tools: RealtimeRig.tools, options: options))
        let session = try #require(o["session"] as? [String: Any])
        #expect(session["type"] == nil)
        #expect(session["modalities"] as? [String] == ["text"])
        #expect(session["instructions"] as? String == "Be brief.")
        let audio = try #require(session["audio"] as? [String: Any])
        let format = try #require((audio["input"] as? [String: Any])?["format"] as? [String: Any])
        #expect(format["type"] as? String == "pcm" && format["sample_rate"] as? Int == 16_000)
        #expect(audio["output"] == nil)
        let turns = try #require(session["turn_detection"] as? [String: Any])
        #expect(turns["type"] as? String == "server_vad")
        #expect(turns["silence_duration_ms"] as? Int == 700)
        #expect(turns["threshold"] as? Double == 0.6)
        #expect((session["input_audio_transcription"] as? [String: Any])?["model"] as? String == "qwen3-asr-flash-realtime")
        #expect(((session["video"] as? [String: Any])?["input"] as? [String: Any])?["representation_compact"] as? String == "normal")
        // Tools sit under `function`.
        let tool = try #require((session["tools"] as? [[String: Any]])?.first)
        #expect(tool["type"] as? String == "function")
        let function = try #require(tool["function"] as? [String: Any])
        #expect(function["name"] as? String == RealtimeRig.tools.first?.name)
        #expect(function["parameters"] != nil)

        options.speak = true
        let spoken = try #require(try Self.object(RealtimeClientEvent.sessionUpdate(instructions: "", tools: [], options: options))["session"] as? [String: Any])
        #expect(spoken["modalities"] as? [String] == ["text", "audio"])
        let out = try #require((spoken["audio"] as? [String: Any])?["output"] as? [String: Any])
        #expect(out["voice"] as? String == "Tina")
        #expect((out["format"] as? [String: Any])?["sample_rate"] as? Int == 24_000)
    }

    @Test func qwenTakesFramesThroughItsImageBuffer() throws {
        let o = try Self.object(RealtimeClientEvent.bufferedImage(Data([0xFF, 0xD8, 0xFF])))
        #expect(o["type"] as? String == "input_image_buffer.append")
        #expect(o["image"] as? String == "/9j/")
    }

    @Test func qwensEventNamesAreRead() {
        #expect(
            RealtimeServerEvent(json: #"{"type":"response.audio.delta","response_id":"r1","delta":"AAAA"}"#)
                == .audioDelta(responseID: "r1", Data([0, 0, 0])))
        #expect(
            RealtimeServerEvent(json: #"{"type":"response.text.delta","response_id":"r1","delta":"好"}"#)
                == .textDelta(responseID: "r1", "好"))
        #expect(
            RealtimeServerEvent(json: #"{"type":"response.audio_transcript.delta","response_id":"r1","delta":"的"}"#)
                == .textDelta(responseID: "r1", "的"))
        // What the user says arrives as settled text and a part still changing.
        #expect(
            RealtimeServerEvent(json: #"{"type":"conversation.item.input_audio_transcription.delta","text":"今天","stash":"天气"}"#)
                == .userTranscriptDelta("今天天气"))
        let call = #"{"type":"response.output_item.done","item":{"type":"function_call","status":"completed","call_id":"c1","name":"act","arguments":" {\"lines\": [\"wait 1\"]}"}}"#
        guard case .functionCall(let c) = RealtimeServerEvent(json: call) else {
            Issue.record("not a function call")
            return
        }
        #expect(c.id == "c1" && c.name == "act")
        let done = #"{"type":"response.done","response":{"id":"r1","status":"completed","usage":{"input_tokens":336,"output_tokens":41,"input_tokens_details":{"text_tokens":228,"audio_tokens":108},"output_tokens_details":{"text_tokens":9,"audio_tokens":32}}}}"#
        guard case .responseDone(_, _, let usage?) = RealtimeServerEvent(json: done) else {
            Issue.record("no usage")
            return
        }
        #expect(usage.inputText == 228 && usage.inputAudio == 108 && usage.outputText == 9 && usage.outputAudio == 32)
    }

    @Test func qwenListensAtSixteenKilohertzAndItsAddressFollowsTheHost() throws {
        #expect(RealtimeDialect.qwen.limits.audioSampleRate == 16_000)
        #expect(RealtimeDialect.qwen.limits.outputSampleRate == 24_000)
        #expect(!RealtimeDialect.qwen.limits.prefersCrops)
        #expect(RealtimeDialect.openAI.limits.audioSampleRate == 24_000)
        let vendor = try #require(try VendorCatalog.bundled()["qwen-cn"])
        #expect(vendor.qwenRealtime(address: nil)?.baseURL?.description == "https://dashscope.aliyuncs.com/api-ws/v1")
        let own = vendor.qwenRealtime(address: "https://ws-example.cn-beijing.maas.aliyuncs.com/compatible-mode/v1")
        #expect(own?.baseURL?.description == "https://ws-example.cn-beijing.maas.aliyuncs.com/api-ws/v1")
        #expect(own?.id == "qwen-cn")
        #expect(LiveModels.defaults["qwen-cn"] == "qwen3.8-omni-flash-realtime")
    }

    @Test func aLargeFrameIsMadeToFit() throws {
        // Noise does not compress: a frame well over the limit.
        let width = 1280, height = 800
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        var seed: UInt32 = 7
        for i in pixels.indices {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            pixels[i] = UInt8(truncatingIfNeeded: seed >> 16)
        }
        let space = CGColorSpaceCreateDeviceRGB()
        let context = try #require(
            CGContext(
                data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try #require(context.makeImage())
        let out = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
        let big = out as Data
        #expect(big.count > RealtimeClientEvent.qwenImageBytes)
        let fitted = try #require(JPEGFit.fit(big, maxBytes: RealtimeClientEvent.qwenImageBytes))
        #expect(fitted.count <= RealtimeClientEvent.qwenImageBytes)
        #expect(fitted.prefix(2) == Data([0xFF, 0xD8]))
        // One that fits is left alone; bytes that are no image give nothing.
        let small = Data([0xFF, 0xD8, 0xFF, 0xD9])
        #expect(JPEGFit.fit(small, maxBytes: 100) == small)
        #expect(JPEGFit.fit(Data(repeating: 1, count: 500), maxBytes: 100) == nil)
    }

    @Test func sessionUpdateConfiguresVoiceInAndOutToolsAndTurnTaking() throws {
        let options = OpenAIRealtimeOptions(model: "gpt-realtime-2.1")
        let text = RealtimeClientEvent.sessionUpdate(instructions: "Be brief.", tools: RealtimeRig.tools, options: options)
        let o = try Self.object(text)
        #expect(o["type"] as? String == "session.update")
        let session = try #require(o["session"] as? [String: Any])
        #expect(session["type"] as? String == "realtime")
        #expect(session["instructions"] as? String == "Be brief.")
        #expect(session["output_modalities"] as? [String] == ["audio"])
        #expect(session["tool_choice"] as? String == "auto")
        let audio = try #require(session["audio"] as? [String: Any])
        let input = try #require(audio["input"] as? [String: Any])
        let format = try #require(input["format"] as? [String: Any])
        #expect(format["type"] as? String == "audio/pcm")
        #expect(format["rate"] as? Int == 24_000)
        #expect(text.contains(#""rate":24000"#), "a whole number, not 24000.0")
        let turns = try #require(input["turn_detection"] as? [String: Any])
        #expect(turns["type"] as? String == "server_vad")
        #expect(turns["silence_duration_ms"] as? Int == 300)
        // Louder than the service's 0.5 before a turn starts, and the
        // service's noise reduction for a laptop microphone before that.
        #expect(turns["threshold"] as? Double == 0.6)
        #expect((input["noise_reduction"] as? [String: Any])?["type"] as? String == "far_field")
        var plain = options
        plain.noiseReduction = nil
        plain.speechThreshold = 0.5
        let bare = try Self.object(RealtimeClientEvent.sessionUpdate(instructions: "", tools: [], options: plain))
        let bareInput = try #require(((bare["session"] as? [String: Any])?["audio"] as? [String: Any])?["input"] as? [String: Any])
        #expect(bareInput["noise_reduction"] == nil)
        #expect((bareInput["turn_detection"] as? [String: Any])?["threshold"] as? Double == 0.5)
        #expect(turns["interrupt_response"] as? Bool == true)
        #expect(turns["create_response"] as? Bool == true)
        #expect((input["transcription"] as? [String: Any])?["model"] as? String == "gpt-live-transcribe")
        let output = try #require(audio["output"] as? [String: Any])
        #expect(output["voice"] as? String == "marin")
        #expect((output["format"] as? [String: Any])?["rate"] as? Int == 24_000)
        let tools = try #require(session["tools"] as? [[String: Any]])
        #expect(tools.count == 1)
        #expect(tools[0]["type"] as? String == "function")
        #expect(tools[0]["name"] as? String == "act")
        #expect((tools[0]["parameters"] as? [String: Any])?["required"] as? [String] == ["lines"])
    }

    @Test func textOnlySessionsAskForTextAndNoVoice() throws {
        var options = OpenAIRealtimeOptions(model: "gpt-realtime-2.1-mini")
        options.speak = false
        options.transcriptionModel = nil
        let session = try #require(try Self.object(RealtimeClientEvent.sessionUpdate(instructions: "", tools: [], options: options))["session"] as? [String: Any])
        #expect(session["output_modalities"] as? [String] == ["text"])
        let audio = try #require(session["audio"] as? [String: Any])
        #expect(audio["output"] == nil)
        #expect((audio["input"] as? [String: Any])?["transcription"] == nil)
    }

    @Test func audioIsBase64PCM() throws {
        let pcm = Data((0..<480).map { UInt8($0 % 256) })
        let o = try Self.object(RealtimeClientEvent.appendAudio(pcm))
        #expect(o["type"] as? String == "input_audio_buffer.append")
        #expect(Data(base64Encoded: try #require(o["audio"] as? String)) == pcm)
    }

    @Test func aFrameIsAUserImageItemWithItsNoteFirst() throws {
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])
        let text = RealtimeClientEvent.image(itemID: "img_3", jpeg: jpeg, note: "The window changed.")
        #expect(text.contains("data:image/jpeg;base64,"), "slashes are not escaped")
        let item = try #require(try Self.object(text)["item"] as? [String: Any])
        #expect(item["id"] as? String == "img_3")
        #expect(item["role"] as? String == "user")
        let content = try #require(item["content"] as? [[String: Any]])
        #expect(content.map { $0["type"] as? String } == ["input_text", "input_image"])
        #expect(content[0]["text"] as? String == "The window changed.")
        #expect(content[1]["image_url"] as? String == "data:image/jpeg;base64," + jpeg.base64EncodedString())
        let bare = try #require(try Self.object(RealtimeClientEvent.image(itemID: "img_4", jpeg: jpeg, note: nil))["item"] as? [String: Any])
        #expect((bare["content"] as? [[String: Any]])?.count == 1)
    }

    @Test func toolCallsAndResultsKeepTheirCallID() throws {
        let call = ToolCall(id: "call_1", name: "find", arguments: .object(["target": .string("Search field")]))
        let item = try #require(try Self.object(RealtimeClientEvent.functionCall(call))["item"] as? [String: Any])
        #expect(item["type"] as? String == "function_call")
        #expect(item["call_id"] as? String == "call_1")
        #expect(item["name"] as? String == "find")
        #expect(item["arguments"] as? String == #"{"target":"Search field"}"#)
        let output = try #require(
            try Self.object(RealtimeClientEvent.functionOutput(callID: "call_1", .object(["ok": .bool(true), "ref": .string("t1")])))["item"]
                as? [String: Any])
        #expect(output["type"] as? String == "function_call_output")
        #expect(output["call_id"] as? String == "call_1")
        #expect(output["output"] as? String == #"{"ok":true,"ref":"t1"}"#)
    }

    @Test func messagesUseTheRoleTheyHad() throws {
        let user = try #require(try Self.object(RealtimeClientEvent.userText("open mail"))["item"] as? [String: Any])
        #expect(user["role"] as? String == "user")
        #expect((user["content"] as? [[String: Any]])?.first?["type"] as? String == "input_text")
        let model = try #require(try Self.object(RealtimeClientEvent.assistantText("Opening."))["item"] as? [String: Any])
        #expect(model["role"] as? String == "assistant")
        #expect((model["content"] as? [[String: Any]])?.first?["type"] as? String == "output_text")
        #expect(try Self.object(RealtimeClientEvent.deleteItem("img_1"))["item_id"] as? String == "img_1")
        #expect(try Self.object(RealtimeClientEvent.cancelResponse)["type"] as? String == "response.cancel")
        #expect(try Self.object(RealtimeClientEvent.createResponse)["type"] as? String == "response.create")
    }
}
