// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import Foundation

/// One server message of `BidiGenerateContent`, read.
///
/// A message carries `usageMetadata` and at most one of the other fields
/// (`setupComplete`, `serverContent`, `toolCall`, `toolCallCancellation`,
/// `goAway`, `sessionResumptionUpdate`, `voiceActivity`); this reads them
/// all anyway, in that order, in case one carries several.
struct GeminiServerMessage: Sendable {
    enum Item: Hashable, Sendable {
        case event(LiveEvent)
        case toolCall(ToolCall, hasID: Bool)
        case cancelled([String])
    }

    var setupComplete = false
    var items: [Item] = []
    /// Seconds until the server ends the connection (`goAway`); nil when the
    /// message has none. 0 when the server gave no time.
    var goAwayIn: Double?
    /// A new resumption handle, when the session can be resumed here.
    var handle: String?
    /// An error the server reported in a message (not through a close code).
    var error: ProviderError?
}

enum GeminiLiveDecoder {
    /// Reads one message (a binary frame arrives as its UTF-8 text).
    /// Throws `ProviderError(.badReply)` when it is not a JSON object.
    static func decode(_ message: String) throws -> GeminiServerMessage {
        let data = Data(message.utf8)
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: data), let object = value.objectValue else {
            throw ProviderError(.badReply, code: "not_json_object")
        }
        return read(object)
    }

    static func read(_ m: [String: JSONValue]) -> GeminiServerMessage {
        var out = GeminiServerMessage()
        out.setupComplete = m["setupComplete"] != nil

        if let error = m["error"]?.objectValue {
            out.error = GeminiErrors.classify(
                error.mapValues(\.foundationObject), httpStatus: error["code"]?.int, reportedStatus: nil, headers: [:])
        }

        if let update = m["sessionResumptionUpdate"]?.objectValue, update["resumable"] == .bool(true),
            case .string(let handle)? = update["newHandle"], !handle.isEmpty
        {
            out.handle = handle
        }

        if let call = m["toolCall"]?.objectValue, case .array(let calls)? = call["functionCalls"] {
            for case .object(let fc) in calls {
                guard case .string(let name)? = fc["name"], !name.isEmpty else { continue }
                let id = fc["id"]?.string
                let args = fc["args"].flatMap { $0.objectValue != nil ? $0 : nil } ?? .object([:])
                out.items.append(.toolCall(ToolCall(id: id ?? "", name: name, arguments: args), hasID: id?.isEmpty == false))
            }
        }

        if let cancel = m["toolCallCancellation"]?.objectValue, case .array(let ids)? = cancel["ids"] {
            let list = ids.compactMap(\.string).filter { !$0.isEmpty }
            if !list.isEmpty { out.items.append(.cancelled(list)) }
        }

        if let away = m["goAway"]?.objectValue {
            out.goAwayIn = away["timeLeft"]?.string.flatMap(GeminiErrors.seconds) ?? 0
        } else if m["goAway"] != nil {
            out.goAwayIn = 0
        }

        if let activity = m["voiceActivity"]?.objectValue, let type = activity["type"]?.string {
            if type == "ACTIVITY_START" { out.items.append(.event(.userSpeaking(true))) }
            if type == "ACTIVITY_END" { out.items.append(.event(.userSpeaking(false))) }
        }

        if let content = m["serverContent"]?.objectValue {
            readContent(content, into: &out)
        }

        if let usage = m["usageMetadata"]?.objectValue {
            out.items.append(.event(.usage(self.usage(usage))))
        }
        return out
    }

    private static func readContent(_ c: [String: JSONValue], into out: inout GeminiServerMessage) {
        if let heard = c["inputTranscription"]?.objectValue, let text = heard["text"]?.string, !text.isEmpty {
            out.items.append(.event(.userTranscript(text, final: heard["finished"] == .bool(true))))
        }
        // Text riding on the interrupted message is the tail of the reply
        // just cut off: the session drops the reply on `.interrupted`, so it
        // is not passed on after it. Audio on it is dropped too.
        let interrupted = c["interrupted"] == .bool(true)
        if interrupted { out.items.append(.event(.interrupted)) }
        if !interrupted, let turn = c["modelTurn"]?.objectValue, case .array(let parts)? = turn["parts"] {
            for case .object(let part) in parts where part["thought"] != .bool(true) {
                if let inline = part["inlineData"]?.objectValue, let b64 = inline["data"]?.string,
                    let pcm = Data(base64Encoded: b64), !isLeadingSilence(pcm)
                {
                    // `LiveEvent.audio` is at the session's output rate; audio
                    // declared at another rate would play wrong, so it is
                    // reported instead of passed on.
                    let rate = inline["mimeType"]?.string.flatMap(sampleRate) ?? GeminiLiveSetup.outputSampleRate
                    if rate == GeminiLiveSetup.outputSampleRate {
                        out.items.append(.event(.audio(pcm)))
                    } else {
                        out.items.append(.event(.warning(code: "audio_rate_\(rate)")))
                    }
                }
                if let text = part["text"]?.string, !text.isEmpty {
                    out.items.append(.event(.modelTranscript(text)))
                }
            }
        }
        if !interrupted, let said = c["outputTranscription"]?.objectValue, let text = said["text"]?.string, !text.isEmpty {
            out.items.append(.event(.modelTranscript(text)))
        }
        // With background reasoning a turn can complete while the server is
        // still working (`IN_PROGRESS`); that is not the end of the turn.
        if c["turnComplete"] == .bool(true), c["interactionStatus"]?.string != "IN_PROGRESS" {
            out.items.append(.event(.turnComplete))
        }
    }

    /// `audio/pcm;rate=24000` → 24000.
    static func sampleRate(_ mime: String) -> Int? {
        for part in mime.split(separator: ";") {
            let pair = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pair.count == 2, pair[0].lowercased() == "rate", let rate = Int(pair[1]), rate > 0 { return rate }
        }
        return nil
    }

    /// A turn can start with a tiny all-zero chunk (4 bytes or fewer) that
    /// would only click.
    static func isLeadingSilence(_ pcm: Data) -> Bool {
        pcm.isEmpty || (pcm.count <= 4 && pcm.allSatisfy { $0 == 0 })
    }

    /// `usageMetadata` by modality. Each response bills the whole context.
    static func usage(_ m: [String: JSONValue]) -> LiveUsage {
        var u = LiveUsage()
        let prompt = m["promptTokensDetails"]?.list ?? []
        for case .object(let d) in prompt {
            let n = d["tokenCount"]?.int ?? 0
            switch d["modality"]?.string {
            case "AUDIO": u.inputAudio += n
            case "IMAGE", "VIDEO": u.inputImage += n
            default: u.inputText += n
            }
        }
        if prompt.isEmpty { u.inputText += m["promptTokenCount"]?.int ?? 0 }
        let response = m["responseTokensDetails"]?.list ?? []
        for case .object(let d) in response {
            let n = d["tokenCount"]?.int ?? 0
            if d["modality"]?.string == "AUDIO" { u.outputAudio += n } else { u.outputText += n }
        }
        if response.isEmpty { u.outputText += m["responseTokenCount"]?.int ?? 0 }
        u.outputText += m["thoughtsTokenCount"]?.int ?? 0
        return u
    }
}

extension JSONValue {
    fileprivate var string: String? {
        if case .string(let s) = self { s } else { nil }
    }

    fileprivate var int: Int? {
        switch self {
        case .number(let n) where n.isFinite: Int(exactly: n.rounded()) ?? nil
        case .string(let s): Int(s)
        default: nil
        }
    }

    fileprivate var list: [JSONValue]? {
        if case .array(let a) = self { a } else { nil }
    }
}
