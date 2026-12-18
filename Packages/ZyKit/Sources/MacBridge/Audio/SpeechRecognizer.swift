import AVFoundation
import Foundation
import Speech

/// Why a push-to-talk recording produced no request.
public enum VoiceFailure: Error, Sendable, Equatable, CaseIterable {
    /// The system has not asked for microphone access yet; the prompt is
    /// shown now and the user holds the key again after answering.
    case microphonePermissionNeeded
    /// Microphone access was turned off in System Settings.
    case microphoneDenied
    /// The microphone could not be opened (no input device, format error).
    case microphoneUnavailable
    /// Speech recognition does not support the speaking language.
    case unsupportedLanguage
    /// The speech model for the language is not installed yet.
    case modelNotInstalled
    /// The recognizer did not become ready in time.
    case recognizerUnavailable
    /// The recognizer failed while listening.
    case recognitionFailed
}

/// One recognition in progress: audio goes in, text comes out.
public protocol RecognitionSession: Sendable {
    /// Results in order. Ends after `finishInput()` once everything heard is
    /// final, or at once after `cancel()`. Throws when recognition fails.
    var transcripts: AsyncThrowingStream<TranscriptUpdate, any Error> { get }

    /// Takes the next chunk of audio. Called in order from one caller at a
    /// time, never after `finishInput()` or `cancel()`.
    func feed(_ chunk: AudioChunk)

    /// No more audio is coming: settle what was heard, then end `transcripts`.
    func finishInput()

    /// Stops now and drops everything; `transcripts` ends.
    func cancel() async
}

/// Starts recognitions. `SystemSpeechRecognizer` is the real one; tests also
/// use fakes that become ready late or never.
public protocol SpeechRecognizing: Sendable {
    /// Loads the model for `locale` and returns a session that takes audio.
    /// This is the slow part (model loading), so push-to-talk opens the
    /// microphone first and calls this while audio is already being held.
    /// Throws `VoiceFailure`.
    func makeSession(locale: Locale, contextualStrings: [String]) async throws -> any RecognitionSession
}

/// On-device recognition with `SpeechAnalyzer` and `SpeechTranscriber`.
///
/// Permission: this needs microphone access only. `SpeechAnalyzer` does not
/// use the speech recognition permission (`SFSpeechRecognizer`
/// authorization): transcription works while that permission was never
/// asked for, so no `NSSpeechRecognitionUsageDescription` prompt is shown.
/// `SystemSpeechRecognizerTests` checks this on every run where the test
/// process has not been granted that permission.
public struct SystemSpeechRecognizer: SpeechRecognizing {
    public init() {}

    /// The supported locale equivalent to `locale` (for example zh-Hans-CN
    /// gives zh_CN), or `VoiceFailure.unsupportedLanguage`.
    public static func resolve(_ locale: Locale) async throws -> Locale {
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            throw VoiceFailure.unsupportedLanguage
        }
        return supported
    }

    /// Whether the transcriber model for `locale` (already resolved) is on
    /// this Mac. A model the system installed for another app counts; it
    /// reports `.supported` until this app reserves it.
    public static func isInstalled(_ locale: Locale) async -> Bool {
        let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        if await AssetInventory.status(forModules: [transcriber]) == .installed { return true }
        let id = locale.identifier(.bcp47)
        return await SpeechTranscriber.installedLocales.contains { $0.identifier(.bcp47) == id }
    }

    public func makeSession(locale: Locale, contextualStrings: [String]) async throws -> any RecognitionSession {
        let resolved = try await Self.resolve(locale)
        guard await Self.isInstalled(resolved) else { throw VoiceFailure.modelNotInstalled }
        let transcriber = SpeechTranscriber(locale: resolved, preset: .progressiveTranscription)
        do {
            return try await AnalyzerSession.start(transcriber: transcriber, contextualStrings: contextualStrings)
        } catch let failure as VoiceFailure {
            throw failure
        } catch {
            throw VoiceFailure.recognitionFailed
        }
    }

    /// Transcribes a whole audio file. Used to check recognition with
    /// recorded or synthesized speech without a microphone.
    public static func transcribe(
        file url: URL, locale: Locale, contextualStrings: [String] = []
    ) async throws -> String {
        let resolved = try await resolve(locale)
        guard await isInstalled(resolved) else { throw VoiceFailure.modelNotInstalled }
        let transcriber = SpeechTranscriber(locale: resolved, preset: .transcription)
        let file = try AVAudioFile(forReading: url)
        let analyzer = try await SpeechAnalyzer(
            inputAudioFile: file, modules: [transcriber], analysisContext: context(contextualStrings),
            finishAfterFile: true)
        var text = TranscriptAccumulator()
        for try await result in transcriber.results {
            text.apply(TranscriptUpdate(text: String(result.text.characters), isFinal: result.isFinal))
        }
        withExtendedLifetime(analyzer) {}
        return text.text
    }

    static func context(_ words: [String]) -> AnalysisContext {
        let context = AnalysisContext()
        let words = ContextualStrings.prepare(words)
        if !words.isEmpty { context.contextualStrings[.general] = words }
        return context
    }
}

/// A running `SpeechAnalyzer` fed from push-to-talk audio.
final class AnalyzerSession: RecognitionSession, @unchecked Sendable {
    let transcripts: AsyncThrowingStream<TranscriptUpdate, any Error>
    private let output: AsyncThrowingStream<TranscriptUpdate, any Error>.Continuation
    private let inputStream: AsyncStream<AnalyzerInput>
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let analyzer: SpeechAnalyzer
    private let lock = NSLock()
    // Guarded by `lock`.
    private let converter: PCMConverter?
    private var ended = false
    private var reader: Task<Void, Never>?

    private init(analyzer: SpeechAnalyzer, converter: PCMConverter?) {
        self.analyzer = analyzer
        self.converter = converter
        (transcripts, output) = AsyncThrowingStream.makeStream(of: TranscriptUpdate.self)
        (inputStream, input) = AsyncStream.makeStream(of: AnalyzerInput.self)
    }

    static func start(transcriber: SpeechTranscriber, contextualStrings: [String]) async throws -> AnalyzerSession {
        guard let capture = AudioChunk.format() else { throw VoiceFailure.recognitionFailed }
        // The analyzer's preferred format; push-to-talk audio is converted to
        // it when it differs from the capture format.
        let format =
            await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber], considering: capture)
            ?? capture
        let converter: PCMConverter?
        if format == capture {
            converter = nil
        } else {
            guard let c = PCMConverter(from: capture, to: format) else { throw VoiceFailure.recognitionFailed }
            converter = c
        }
        let analyzer = SpeechAnalyzer(
            modules: [transcriber], options: .init(priority: .userInitiated, modelRetention: .lingering))
        if !contextualStrings.isEmpty {
            try await analyzer.setContext(SystemSpeechRecognizer.context(contextualStrings))
        }
        try await analyzer.prepareToAnalyze(in: format)
        let session = AnalyzerSession(analyzer: analyzer, converter: converter)
        session.read(transcriber)
        try await analyzer.start(inputSequence: session.inputStream)
        return session
    }

    private func read(_ transcriber: SpeechTranscriber) {
        let output = self.output
        let task = Task {
            do {
                for try await result in transcriber.results {
                    output.yield(TranscriptUpdate(text: String(result.text.characters), isFinal: result.isFinal))
                }
                output.finish()
            } catch {
                output.finish(throwing: VoiceFailure.recognitionFailed)
            }
        }
        lock.lock()
        reader = task
        lock.unlock()
    }

    func feed(_ chunk: AudioChunk) {
        lock.lock()
        defer { lock.unlock() }
        guard !ended, var buffer = chunk.pcmBuffer() else { return }
        if let converter {
            guard let converted = converter.convert(buffer) else { return }
            buffer = converted
        }
        input.yield(AnalyzerInput(buffer: buffer))
    }

    func finishInput() {
        lock.lock()
        guard !ended else {
            lock.unlock()
            return
        }
        ended = true
        lock.unlock()
        input.finish()
        let analyzer = self.analyzer
        let output = self.output
        Task {
            do {
                try await analyzer.finalizeAndFinishThroughEndOfInput()
            } catch {
                output.finish(throwing: VoiceFailure.recognitionFailed)
            }
        }
    }

    func cancel() async {
        let reader = lock.withLock { () -> Task<Void, Never>? in
            ended = true
            return self.reader
        }
        input.finish()
        await analyzer.cancelAndFinishNow()
        reader?.cancel()
        output.finish()
    }
}
