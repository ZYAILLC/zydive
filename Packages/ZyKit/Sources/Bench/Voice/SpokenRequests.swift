import AppCore
import Foundation
import MacBridge
import Providers

/// Which recognizer hears the spoken requests (`--voice`).
public enum VoiceSource: String, Sendable, CaseIterable, Codable {
    /// macOS speech recognition, on this Mac.
    case system
    /// OpenAI after the speech, with this Mac's recognition alongside, as
    /// the app does with OpenAI recognition on.
    case openai
}

/// How a spoken request was heard.
public struct SpokenCheck: Sendable, Codable, Equatable {
    /// The request as written.
    public let said: String
    /// What the recognizer made of it; this is what the task got.
    public let heard: String
    /// Edits per character between the two, ignoring case, spaces and
    /// punctuation (0 is word for word).
    public let errorRate: Double
    /// From the end of the speech to the settled text, in milliseconds.
    public let recognizeMs: Double

    public init(said: String, heard: String, recognizeMs: Double) {
        self.said = said
        self.heard = heard
        self.recognizeMs = recognizeMs
        errorRate = Self.errorRate(said: said, heard: heard)
    }

    public var exact: Bool { errorRate == 0 }

    /// Character edit distance over the said length, both reduced to letters
    /// and digits (Chinese characters included), lower-cased.
    static func errorRate(said: String, heard: String) -> Double {
        let a = Array(reduce(said)), b = Array(reduce(heard))
        guard !a.isEmpty else { return b.isEmpty ? 0 : 1 }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var previous = row[0]
            row[0] = i
            for j in stride(from: 1, through: b.count, by: 1) {
                let kept = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, previous + (a[i - 1] == b[j - 1] ? 0 : 1))
                previous = kept
            }
        }
        return Double(row[b.count]) / Double(a.count)
    }

    static func reduce(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }
}

/// Says each request aloud into audio with the system voices (nothing is
/// played), English words in an English voice and Chinese in a Chinese one
/// like a bilingual speaker, and hears it with a recognizer as the app
/// would. The text heard becomes the task's request.
public struct SpokenRequests: Sendable {
    public let source: VoiceSource
    let recognizer: any SpeechRecognizing
    /// The speaking language the recognizer is set to, per task language.
    let locale: @Sendable (TaskLanguage) -> Locale
    let timeout: Double

    public init(
        source: VoiceSource, recognizer: any SpeechRecognizing, timeout: Double = 30,
        locale: @escaping @Sendable (TaskLanguage) -> Locale = SpokenRequests.matchingLocale
    ) {
        self.source = source
        self.recognizer = recognizer
        self.timeout = timeout
        self.locale = locale
    }

    /// The speaking language set to the task's own language.
    public static let matchingLocale: @Sendable (TaskLanguage) -> Locale = {
        Locale(identifier: $0 == .zh ? "zh-CN" : "en-US")
    }

    /// Why requests cannot be spoken here, or nil.
    public static func unavailableReason() -> String? {
        FileManager.default.isExecutableFile(atPath: "/usr/bin/say") ? nil : "/usr/bin/say is missing"
    }

    /// The request said and heard, or why that failed.
    public func hear(_ text: String, _ language: TaskLanguage) async -> Result<SpokenCheck, SpokenFailure> {
        let samples: [Int16]
        do {
            samples = try Speaker.say(text)
        } catch {
            return .failure(.speaking("\(error)"))
        }
        let session: any RecognitionSession
        do {
            session = try await recognizer.makeSession(locale: locale(language), contextualStrings: [])
        } catch {
            return .failure(.recognizer("\(error)"))
        }
        let reader = Task<Result<String, SpokenFailure>, Never> {
            var transcript = TranscriptAccumulator()
            do {
                for try await update in session.transcripts { transcript.apply(update) }
                return .success(transcript.text)
            } catch {
                return .failure(.recognizer("\(error)"))
            }
        }
        // 0.1 s pieces, as the microphone delivers them, but without waiting.
        let piece = Int(AudioChunk.captureSampleRate / 10)
        var start = 0
        while start < samples.count {
            let end = min(samples.count, start + piece)
            session.feed(AudioChunk(samples: Array(samples[start..<end])))
            start = end
        }
        let finished = Date()
        session.finishInput()
        let timeout = self.timeout
        let timer = Task {
            try? await Task.sleep(for: .seconds(timeout))
            if !Task.isCancelled { await session.cancel() }
        }
        let result = await reader.value
        timer.cancel()
        let ms = Date().timeIntervalSince(finished) * 1000
        switch result {
        case .success(let heard) where heard.isEmpty: return .failure(.nothingHeard)
        case .success(let heard): return .success(SpokenCheck(said: text, heard: heard, recognizeMs: ms))
        case .failure(let failure): return .failure(failure)
        }
    }
}

public enum SpokenFailure: Error, Sendable, Equatable, CustomStringConvertible {
    case speaking(String)
    case recognizer(String)
    case nothingHeard

    public var description: String {
        switch self {
        case .speaking(let why): "the request could not be spoken: \(why)"
        case .recognizer(let why): "recognition failed: \(why)"
        case .nothingHeard: "nothing was heard"
        }
    }
}

/// Speech from `/usr/bin/say` at the capture format (16 kHz mono 16-bit),
/// read back from temporary files that are removed at once.
enum Speaker {
    static let englishVoice = "Samantha"
    static let chineseVoice = "Tingting"
    /// Silence between the pieces of a mixed sentence, in seconds.
    static let gap = 0.08
    /// Silence before and after the sentence, as a real recording has from
    /// the key going down to the first word (without it, recognizers tend
    /// to drop the first word).
    static let edge = 0.3

    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    static func say(_ text: String) throws -> [Int16] {
        let dir = FileManager.default.temporaryDirectory.appending(path: "zy-bench-speech-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var out: [Int16] = []
        for (i, run) in runs(text).enumerated() {
            let url = dir.appending(path: "part\(i).wav")
            try run_("/usr/bin/say", [
                "--file-format=WAVE", "--data-format=LEI16@\(Int(AudioChunk.captureSampleRate))", "-o", url.path,
                "-v", run.chinese ? chineseVoice : englishVoice, run.text,
            ])
            if !out.isEmpty { out += Array(repeating: 0, count: Int(gap * AudioChunk.captureSampleRate)) }
            out += try samples(Data(contentsOf: url))
        }
        guard !out.isEmpty else { throw Failure(description: "no speech") }
        let silence = [Int16](repeating: 0, count: Int(edge * AudioChunk.captureSampleRate))
        return silence + out + silence
    }

    /// The sentence in runs for one voice each: Chinese characters go to the
    /// Chinese voice, Latin letters and digits to the English one; spaces and
    /// punctuation stay with the run they are in.
    static func runs(_ text: String) -> [(text: String, chinese: Bool)] {
        var out: [(text: String, chinese: Bool)] = []
        var current = ""
        var chinese: Bool?
        for ch in text {
            let kind: Bool? = ch.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) }
                ? true : (ch.isASCII && (ch.isLetter || ch.isNumber) ? false : nil)
            if let kind, let c = chinese, kind != c, !current.trimmingCharacters(in: .whitespaces).isEmpty {
                out.append((current, c))
                current = ""
            }
            if let kind { chinese = kind }
            current.append(ch)
        }
        if !current.trimmingCharacters(in: .whitespaces).isEmpty { out.append((current, chinese ?? false)) }
        return out
    }

    /// The samples of a 16-bit WAV file's data chunk.
    static func samples(_ wav: Data) throws -> [Int16] {
        let bytes = [UInt8](wav)
        var i = 12
        while i + 8 <= bytes.count {
            let id = String(decoding: bytes[i..<i + 4], as: UTF8.self)
            let size = Int(bytes[i + 4]) | Int(bytes[i + 5]) << 8 | Int(bytes[i + 6]) << 16 | Int(bytes[i + 7]) << 24
            if id == "data" {
                let end = min(bytes.count, i + 8 + size)
                var out: [Int16] = []
                out.reserveCapacity((end - i - 8) / 2)
                var j = i + 8
                while j + 1 < end {
                    out.append(Int16(bitPattern: UInt16(bytes[j]) | UInt16(bytes[j + 1]) << 8))
                    j += 2
                }
                return out
            }
            i += 8 + size + (size & 1)
        }
        throw Failure(description: "no audio in the WAV file")
    }

    private static func run_(_ path: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(filePath: path)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw Failure(description: "say exited with \(p.terminationStatus)") }
    }
}

extension SpokenRequests {
    /// Where `--voice openai` sends the spoken requests, for the consent
    /// question; nil when the vendor table has no OpenAI.
    public static func openAIAddress(_ catalog: VendorCatalog) -> ServiceAddress? {
        catalog[OpenAITranscription.vendorID]?.baseURL
    }

    /// The spoken requests for `source`, or why they cannot be made. OpenAI
    /// uses the key the app saved; the person at the terminal agreed already.
    public static func make(_ source: VoiceSource, catalog: VendorCatalog) -> Result<SpokenRequests, SpokenFailure> {
        if let reason = unavailableReason() { return .failure(.speaking(reason)) }
        switch source {
        case .system:
            return .success(SpokenRequests(source: .system, recognizer: SystemSpeechRecognizer()))
        case .openai:
            guard let openAI = catalog[OpenAITranscription.vendorID], let base = openAI.baseURL else {
                return .failure(.recognizer("the vendor table has no OpenAI"))
            }
            let keys = KeychainStore()
            guard (try? keys.hint(for: openAI.id)) != nil else {
                return .failure(.recognizer("no OpenAI API key is saved (add one in the app under Models)"))
            }
            let consents = RunConsent(vendor: openAI.id, address: base)
            let cloud = OpenAITranscription(
                vendor: openAI, transport: ProviderTransport(consents: consents, credentials: keys, wire: URLSessionWire()))
            let recognizer = CloudSpeechRecognizer(local: SystemSpeechRecognizer()) { wav, hints in
                try await cloud.transcribe(wav: wav, hints: hints)
            }
            return .success(SpokenRequests(source: .openai, recognizer: recognizer))
        }
    }
}
