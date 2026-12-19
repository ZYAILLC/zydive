import Foundation
import Synchronization

/// Recognition by a cloud service (OpenAI) that detects the spoken language
/// itself, with on-device recognition alongside.
///
/// While the user speaks, the on-device recognizer's guess is shown, as
/// with on-device recognition alone. Once the talk key is released the
/// whole recording goes to `transcribe`, and its text replaces the guess.
/// When the cloud fails (offline, key refused), the on-device text is kept,
/// so a recording is never lost to the network. The recording stays in
/// memory and is dropped when the session ends.
public struct CloudSpeechRecognizer: SpeechRecognizing {
    /// Turns a WAV recording into text. `hints` are words that may come up
    /// (app names, the user's words); the language is not given.
    public typealias Transcribe = @Sendable (_ wav: Data, _ hints: [String]) async throws -> String

    let local: (any SpeechRecognizing)?
    let transcribe: Transcribe
    let settleBudget: Double

    /// `local`: on-device recognition for the words shown while speaking and
    /// as the fallback; nil shows nothing until the cloud answers.
    /// `settleBudget`: seconds to wait for the cloud after release.
    public init(local: (any SpeechRecognizing)?, settleBudget: Double = 15, transcribe: @escaping Transcribe) {
        self.local = local
        self.transcribe = transcribe
        self.settleBudget = settleBudget
    }

    public func makeSession(locale: Locale, contextualStrings: [String]) async throws -> any RecognitionSession {
        // On-device recognition may not listen in this language (model
        // missing, not supported): the cloud still does.
        var localSession: (any RecognitionSession)?
        if let local { localSession = try? await local.makeSession(locale: locale, contextualStrings: contextualStrings) }
        return CloudRecognitionSession(
            local: localSession, hints: contextualStrings, traditional: ChineseScript.prefersTraditional(locale),
            settleBudget: settleBudget, transcribe: transcribe)
    }
}

final class CloudRecognitionSession: RecognitionSession {
    private struct State {
        var samples: [Int16] = []
        var sampleRate = AudioChunk.captureSampleRate
        /// The on-device recognizer said something.
        var heardLocally = false
        /// The transcript stream has ended (or the cloud's text was sent).
        var closed = false
        var cloud: Task<Void, Never>?
        var reader: Task<Void, Never>?
    }

    let transcripts: AsyncThrowingStream<TranscriptUpdate, any Error>
    let settleBudget: Double?
    private let sink: AsyncThrowingStream<TranscriptUpdate, any Error>.Continuation
    private let local: (any RecognitionSession)?
    private let hints: [String]
    private let traditional: Bool
    private let transcribe: CloudSpeechRecognizer.Transcribe
    private let state = Mutex(State())

    init(
        local: (any RecognitionSession)?, hints: [String], traditional: Bool, settleBudget: Double,
        transcribe: @escaping CloudSpeechRecognizer.Transcribe
    ) {
        self.local = local
        self.hints = hints
        self.traditional = traditional
        self.settleBudget = settleBudget
        self.transcribe = transcribe
        (transcripts, sink) = AsyncThrowingStream.makeStream(of: TranscriptUpdate.self)
        guard let local else { return }
        let reader = Task { [weak self] in
            do {
                for try await update in local.transcripts { self?.forward(update) }
            } catch {}
        }
        state.withLock { $0.reader = reader }
    }

    func feed(_ chunk: AudioChunk) {
        state.withLock { s in
            guard !s.closed else { return }
            s.sampleRate = chunk.sampleRate
            s.samples.append(contentsOf: chunk.samples)
        }
        local?.feed(chunk)
    }

    func finishInput() {
        local?.finishInput()
        let (samples, rate) = state.withLock { ($0.samples, $0.sampleRate) }
        let wav = WAVFile.encode(samples, sampleRate: rate)
        let hints = hints, traditional = traditional, transcribe = transcribe
        let task = Task { [weak self] in
            do {
                let text = try await transcribe(wav, hints)
                guard !Task.isCancelled else { return }
                await self?.settle(ChineseScript.normalize(text, traditional: traditional))
            } catch {
                await self?.keepLocal()
            }
        }
        state.withLock { $0.cloud = task }
    }

    func cancel() async {
        let (cloud, reader) = state.withLock { s -> (Task<Void, Never>?, Task<Void, Never>?) in
            s.closed = true
            s.samples = []
            return (s.cloud, s.reader)
        }
        cloud?.cancel()
        reader?.cancel()
        await local?.cancel()
        sink.finish()
    }

    /// The on-device guess, shown while the cloud has not answered.
    private func forward(_ update: TranscriptUpdate) {
        state.withLock { s in
            guard !s.closed else { return }
            if !update.text.isEmpty { s.heardLocally = true }
            sink.yield(update)
        }
    }

    /// The cloud's text replaces the guess and ends the transcript.
    private func settle(_ text: String) async {
        let reader = state.withLock { s -> Task<Void, Never>? in
            guard !s.closed else { return nil }
            s.closed = true
            s.samples = []
            sink.yield(TranscriptUpdate(text: text, isFinal: true, replacesAll: true))
            sink.finish()
            return s.reader
        }
        reader?.cancel()
        await local?.cancel()
    }

    /// The cloud failed: the on-device text stands once it is settled. With
    /// nothing heard on this Mac either, recognition failed.
    private func keepLocal() async {
        let reader = state.withLock { $0.reader }
        await reader?.value
        state.withLock { s in
            guard !s.closed else { return }
            s.closed = true
            s.samples = []
            if s.heardLocally {
                sink.finish()
            } else {
                sink.finish(throwing: VoiceFailure.recognitionFailed)
            }
        }
    }
}

/// A recording as a WAV file (16-bit mono PCM), for cloud recognition.
enum WAVFile {
    static func encode(_ samples: [Int16], sampleRate: Double) -> Data {
        let rate = UInt32(sampleRate.rounded())
        let dataBytes = UInt32(samples.count * 2)
        var out = Data(capacity: 44 + Int(dataBytes))
        func put(_ text: String) { out.append(Data(text.utf8)) }
        func put32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
        func put16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
        put("RIFF")
        put32(36 + dataBytes)
        put("WAVE")
        put("fmt ")
        put32(16)
        put16(1)  // PCM
        put16(1)  // mono
        put32(rate)
        put32(rate * 2)  // bytes per second
        put16(2)  // block align
        put16(16)  // bits per sample
        put("data")
        put32(dataBytes)
        // Little-endian samples, as Apple silicon keeps them in memory.
        samples.withUnsafeBytes { out.append(contentsOf: $0) }
        return out
    }
}

/// Simplified or traditional Chinese in recognized text.
enum ChineseScript {
    /// True when the speaking language is Chinese written in traditional
    /// characters (zh-TW, zh-HK, zh-MO, zh-Hant).
    static func prefersTraditional(_ locale: Locale) -> Bool {
        let tag = SpokenLanguage.Tag(locale.identifier)
        return tag.base == "zh" && tag.chineseScript == "Hant"
    }

    /// Cloud recognition sometimes answers Chinese speech in traditional
    /// characters; a user who speaks simplified Chinese gets simplified
    /// text, and the other way round. Text without Chinese is unchanged.
    static func normalize(_ text: String, traditional: Bool) -> String {
        guard text.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) else { return text }
        let transform = StringTransform(traditional ? "Hans-Hant" : "Hant-Hans")
        return text.applyingTransform(transform, reverse: false) ?? text
    }
}

/// The recognizer push-to-talk uses for its next recording, chosen just
/// before each one (the setting, a key or agreement added since).
public final class ChosenRecognizer: SpeechRecognizing {
    private let current: Mutex<any SpeechRecognizing>

    public init(_ initial: any SpeechRecognizing) {
        current = Mutex(initial)
    }

    public func use(_ recognizer: any SpeechRecognizing) {
        current.withLock { $0 = recognizer }
    }

    public func makeSession(locale: Locale, contextualStrings: [String]) async throws -> any RecognitionSession {
        let recognizer = current.withLock { $0 }
        return try await recognizer.makeSession(locale: locale, contextualStrings: contextualStrings)
    }
}
