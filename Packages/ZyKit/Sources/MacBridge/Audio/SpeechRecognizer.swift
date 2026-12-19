import AVFoundation
import Foundation
import Speech
import Synchronization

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

    /// After release, how long (seconds) to wait for the last words; nil
    /// uses push-to-talk's own budget. Cloud recognition needs longer, as
    /// it only starts once all the audio is in.
    var settleBudget: Double? { get }
}

extension RecognitionSession {
    public var settleBudget: Double? { nil }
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

/// Which system transcriber turns speech into text.
///
/// Measured on synthesized mixed Chinese and English commands
/// (`SpeechVocabularyBenchmarkTests`): `SpeechTranscriber` ignores
/// contextual strings entirely; `DictationTranscriber` uses them and gets
/// more of the given words right, but in mixed speech it drops whole
/// English words far more often, so its text is worse overall. The
/// transcriber is the default.
public enum SpeechEngine: String, Sendable, CaseIterable {
    /// `SpeechTranscriber`. Contextual strings make no difference to it.
    case transcriber
    /// `DictationTranscriber`, which uses contextual strings.
    case dictation
}

/// On-device recognition with `SpeechAnalyzer` and a system transcriber
/// (`SpeechEngine`).
///
/// Permission: this needs microphone access only. `SpeechAnalyzer` does not
/// use the speech recognition permission (`SFSpeechRecognizer`
/// authorization): transcription works while that permission was never
/// asked for, so no `NSSpeechRecognitionUsageDescription` prompt is shown.
/// `SystemSpeechRecognizerTests` checks this on every run where the test
/// process has not been granted that permission.
public struct SystemSpeechRecognizer: SpeechRecognizing {
    public var engine: SpeechEngine

    /// The contextual strings go to the analyzer with either engine. When
    /// dictation cannot listen in the language here (not supported, model
    /// missing), the transcriber listens instead.
    public init(engine: SpeechEngine = .transcriber) {
        self.engine = engine
    }

    /// The supported locale equivalent to `locale` (for example zh-Hans-CN
    /// gives zh_CN), or `VoiceFailure.unsupportedLanguage`.
    public static func resolve(_ locale: Locale, engine: SpeechEngine = .transcriber) async throws -> Locale {
        let supported: Locale?
        switch engine {
        case .transcriber: supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale)
        case .dictation: supported = await DictationTranscriber.supportedLocale(equivalentTo: locale)
        }
        guard let supported else { throw VoiceFailure.unsupportedLanguage }
        return supported
    }

    /// Whether the model for `locale` (already resolved) is on this Mac. A
    /// model the system installed for another app counts; it reports
    /// `.supported` until this app reserves it.
    public static func isInstalled(_ locale: Locale, engine: SpeechEngine = .transcriber) async -> Bool {
        let module = TranscriberModule.make(engine, locale: locale, live: true)
        if await AssetInventory.status(forModules: [module.module]) == .installed { return true }
        let id = locale.identifier(.bcp47)
        let installed: [Locale]
        switch engine {
        case .transcriber: installed = await SpeechTranscriber.installedLocales
        case .dictation: installed = await DictationTranscriber.installedLocales
        }
        return installed.contains { $0.identifier(.bcp47) == id }
    }

    public func makeSession(locale: Locale, contextualStrings: [String]) async throws -> any RecognitionSession {
        var engine = self.engine
        var ready = await Self.ready(locale, engine: engine)
        if case .failure = ready, engine != .transcriber {
            engine = .transcriber
            ready = await Self.ready(locale, engine: engine)
        }
        let module = TranscriberModule.make(engine, locale: try ready.get(), live: true)
        do {
            return try await AnalyzerSession.start(module: module, contextualStrings: contextualStrings)
        } catch let failure as VoiceFailure {
            throw failure
        } catch {
            throw VoiceFailure.recognitionFailed
        }
    }

    /// The resolved locale when `engine` supports it and its model is here.
    static func ready(_ locale: Locale, engine: SpeechEngine) async -> Result<Locale, VoiceFailure> {
        do {
            let resolved = try await resolve(locale, engine: engine)
            return await isInstalled(resolved, engine: engine) ? .success(resolved) : .failure(.modelNotInstalled)
        } catch let failure as VoiceFailure {
            return .failure(failure)
        } catch {
            return .failure(.unsupportedLanguage)
        }
    }

    /// Transcribes a whole audio file. Used to check recognition with
    /// recorded or synthesized speech without a microphone.
    public static func transcribe(
        file url: URL, locale: Locale, contextualStrings: [String] = [], engine: SpeechEngine = .transcriber
    ) async throws -> String {
        let resolved = try await resolve(locale, engine: engine)
        guard await isInstalled(resolved, engine: engine) else { throw VoiceFailure.modelNotInstalled }
        let module = TranscriberModule.make(engine, locale: resolved, live: false)
        let file = try AVAudioFile(forReading: url)
        let analyzer = try await SpeechAnalyzer(
            inputAudioFile: file, modules: [module.module], analysisContext: context(contextualStrings),
            finishAfterFile: true)
        let text = Mutex(TranscriptAccumulator())
        try await module.read { update in text.withLock { $0.apply(update) } }
        withExtendedLifetime(analyzer) {}
        return text.withLock { $0.text }
    }

    static func context(_ words: [String]) -> AnalysisContext {
        let context = AnalysisContext()
        let words = ContextualStrings.prepare(words)
        if !words.isEmpty { context.contextualStrings[.general] = words }
        return context
    }
}

/// A transcriber module and how to read its results as `TranscriptUpdate`s.
struct TranscriberModule: Sendable {
    let module: any SpeechModule
    /// Reads every result in order; returns when the results end.
    let read: @Sendable (_ yield: @Sendable (TranscriptUpdate) -> Void) async throws -> Void

    /// `live`: results while audio is still coming (push-to-talk); otherwise
    /// settled results only (whole files).
    static func make(_ engine: SpeechEngine, locale: Locale, live: Bool) -> TranscriberModule {
        switch engine {
        case .transcriber:
            let t = SpeechTranscriber(locale: locale, preset: live ? .progressiveTranscription : .transcription)
            return TranscriberModule(module: t) { yield in
                for try await r in t.results { yield(TranscriptUpdate(text: String(r.text.characters), isFinal: r.isFinal)) }
            }
        case .dictation:
            let t = DictationTranscriber(locale: locale, preset: live ? .progressiveShortDictation : .shortDictation)
            return TranscriberModule(module: t) { yield in
                for try await r in t.results { yield(TranscriptUpdate(text: String(r.text.characters), isFinal: r.isFinal)) }
            }
        }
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

    static func start(module: TranscriberModule, contextualStrings: [String]) async throws -> AnalyzerSession {
        guard let capture = AudioChunk.format() else { throw VoiceFailure.recognitionFailed }
        // The analyzer's preferred format; push-to-talk audio is converted to
        // it when it differs from the capture format.
        let format =
            await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module.module], considering: capture)
            ?? capture
        let converter: PCMConverter?
        if format == capture {
            converter = nil
        } else {
            guard let c = PCMConverter(from: capture, to: format) else { throw VoiceFailure.recognitionFailed }
            converter = c
        }
        let analyzer = SpeechAnalyzer(
            modules: [module.module], options: .init(priority: .userInitiated, modelRetention: .lingering))
        if !contextualStrings.isEmpty {
            try await analyzer.setContext(SystemSpeechRecognizer.context(contextualStrings))
        }
        try await analyzer.prepareToAnalyze(in: format)
        let session = AnalyzerSession(analyzer: analyzer, converter: converter)
        session.read(module)
        try await analyzer.start(inputSequence: session.inputStream)
        return session
    }

    private func read(_ module: TranscriberModule) {
        let output = self.output
        let task = Task {
            do {
                try await module.read { output.yield($0) }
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
