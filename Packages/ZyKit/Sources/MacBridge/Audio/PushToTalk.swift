import AppCore
import Foundation
import Synchronization

/// What push-to-talk reports to the interface, in order.
public enum VoiceEvent: Sendable, Equatable {
    /// The microphone is open: play the start cue and show "Listening".
    case listening
    /// Input level (0...1) for the listening animation.
    case level(Double)
    /// Everything heard so far (settled text plus the current guess).
    case transcript(String)
    /// The key was released; the last words are being settled.
    case finishing
    /// The recording is over. Always the last event of a recording.
    case finished(VoiceOutcome)
}

/// How a push-to-talk recording ended.
public enum VoiceOutcome: Sendable, Equatable {
    /// Text to hand to the request router. `reachedTimeLimit` is true when
    /// listening stopped at the time limit rather than on release.
    case heard(String, reachedTimeLimit: Bool)
    /// Nothing was said (or nothing recognizable): show "Didn't catch that"
    /// and send no request.
    case nothingHeard
    /// Esc during the recording.
    case cancelled
    case failed(VoiceFailure)

    /// The text to send, or nil when no request should be made.
    public var request: String? {
        if case .heard(let text, _) = self { return text }
        return nil
    }
}

/// Hold-to-talk with on-device recognition.
///
/// Key down opens the microphone at once and starts loading the
/// recognizer; audio heard meanwhile is held (`AudioRouter`) and fed first,
/// so the first word is kept. Text is reported while the user speaks. Key
/// up stops the microphone and settles the last words, waiting at most
/// `Limits.finalizeBudget` once the recognizer has all the audio. Esc
/// (`cancel()`) drops everything. Listening ends by itself after
/// `Limits.maxDuration`. Silence gives `.nothingHeard` without waiting for
/// the recognizer. Audio is kept in memory only and dropped when the
/// recording ends.
///
/// The `observer` (reading aloud) hears `talkStarted` before the microphone
/// opens, so speech stops the moment the user starts talking and is never
/// recorded, and `talkEnded` once the recording is over.
public actor PushToTalk {
    public struct Limits: Sendable, Equatable {
        /// Listening stops by itself after this many seconds.
        public var maxDuration: Double
        /// After release (and once the recognizer has all the audio), wait at
        /// most this long for the last words to settle.
        public var finalizeBudget: Double
        /// After release, wait at most this long for a recognizer that is
        /// still loading.
        public var readyTimeout: Double
        /// Chunks below this level (0...1, -50...0 dBFS) count as silence.
        public var silenceLevel: Double
        /// Less speech than this many seconds counts as nothing said.
        public var minimumSpeech: Double

        public init(
            maxDuration: Double = 60, finalizeBudget: Double = 0.5, readyTimeout: Double = 10,
            silenceLevel: Double = 0.2, minimumSpeech: Double = 0.1
        ) {
            self.maxDuration = maxDuration
            self.finalizeBudget = finalizeBudget
            self.readyTimeout = readyTimeout
            self.silenceLevel = silenceLevel
            self.minimumSpeech = minimumSpeech
        }

        public static let standard = Limits()
    }

    /// A running recognizer and the task reading its results (true when the
    /// results ended normally).
    struct Running: Sendable {
        let session: any RecognitionSession
        let reader: Task<Bool, Never>
    }

    private struct Take {
        let id: Int
        let router: AudioRouter
        let transcript: TranscriptBox
        let prepare: Task<Result<Running, VoiceFailure>, Never>
        let timer: Task<Void, Never>
        var finishing: Task<VoiceOutcome, Never>?
    }

    public nonisolated let events: AsyncStream<VoiceEvent>
    private nonisolated let sink: AsyncStream<VoiceEvent>.Continuation
    private let microphone: any MicrophoneSource
    private let recognizer: any SpeechRecognizing
    private let clock: any SessionClock
    private let observer: (any TalkObserver)?
    public nonisolated let limits: Limits
    private var take: Take?
    private var lastID = 0

    public init(
        microphone: any MicrophoneSource, recognizer: any SpeechRecognizing,
        clock: any SessionClock = SystemSessionClock(), limits: Limits = .standard,
        observer: (any TalkObserver)? = nil
    ) {
        self.observer = observer
        self.microphone = microphone
        self.recognizer = recognizer
        self.clock = clock
        self.limits = limits
        (events, sink) = AsyncStream.makeStream(of: VoiceEvent.self)
    }

    /// True from key down until the recording has finished.
    public var isActive: Bool { take != nil }

    /// Seconds of audio held while the recognizer loads (for tests and
    /// diagnostics); 0 when idle.
    public var heldSeconds: Double { take?.router.heldSeconds ?? 0 }

    /// The talk key went down. Opens the microphone before anything else.
    /// `context` supplies contextual strings (app names, the user's words);
    /// it runs after the microphone is open, so it never delays listening.
    /// Returns false when nothing started (already listening, or a
    /// microphone problem, which is reported as `.finished(.failed)`).
    @discardableResult
    public func keyDown(locale: Locale, context: @escaping @Sendable () async -> [String] = { [] }) -> Bool {
        guard take == nil else { return false }
        // The user wants to talk: stop reading aloud before anything else.
        observer?.talkStarted()
        switch microphone.authorization {
        case .authorized:
            break
        case .notDetermined:
            sink.yield(.finished(.failed(.microphonePermissionNeeded)))
            observer?.talkEnded()
            let microphone = self.microphone
            Task { _ = await microphone.requestAccess() }
            return false
        case .denied:
            sink.yield(.finished(.failed(.microphoneDenied)))
            observer?.talkEnded()
            return false
        }
        let sink = self.sink
        let router = AudioRouter(
            capacity: max(limits.maxDuration, AudioRouter.minimumPreRoll), silenceLevel: limits.silenceLevel,
            onLevel: { sink.yield(.level($0)) })
        do {
            try microphone.start { router.receive($0) }
        } catch {
            sink.yield(.finished(.failed(.microphoneUnavailable)))
            observer?.talkEnded()
            return false
        }
        sink.yield(.listening)

        lastID += 1
        let id = lastID
        let observer = self.observer
        let transcript = TranscriptBox(sink: sink, onEnd: { observer?.talkEnded() })
        let recognizer = self.recognizer
        let prepare = Task<Result<Running, VoiceFailure>, Never> {
            do {
                let words = ContextualStrings.prepare(await context())
                let session = try await recognizer.makeSession(locale: locale, contextualStrings: words)
                if Task.isCancelled {
                    await session.cancel()
                    return .failure(.recognizerUnavailable)
                }
                let reader = Task<Bool, Never> {
                    do {
                        for try await update in session.transcripts { transcript.apply(update) }
                        return true
                    } catch {
                        return false
                    }
                }
                router.attach(session)
                return .success(Running(session: session, reader: reader))
            } catch let failure as VoiceFailure {
                return .failure(failure)
            } catch {
                return .failure(.recognitionFailed)
            }
        }
        let clock = self.clock
        let maxDuration = limits.maxDuration
        let timer = Task { [weak self] in
            do { try await clock.sleep(seconds: maxDuration) } catch { return }
            await self?.finish(id: id, reachedTimeLimit: true)
        }
        take = Take(id: id, router: router, transcript: transcript, prepare: prepare, timer: timer)
        return true
    }

    /// The talk key was released. Returns the outcome (also sent as
    /// `.finished`), or nil when nothing was being recorded, for example
    /// because the time limit already ended it.
    @discardableResult
    public func keyUp() async -> VoiceOutcome? {
        guard let t = take else { return nil }
        return await finish(id: t.id, reachedTimeLimit: false)
    }

    /// Esc: stop listening and drop everything. No request is made.
    public func cancel() {
        guard let t = take else { return }
        take = nil
        microphone.stop()
        t.router.discard()
        t.timer.cancel()
        t.prepare.cancel()
        let prepare = t.prepare
        Task {
            if case .success(let running) = await prepare.value { await running.session.cancel() }
        }
        _ = t.transcript.finish { _ in .cancelled }
    }

    @discardableResult
    private func finish(id: Int, reachedTimeLimit: Bool) async -> VoiceOutcome? {
        guard var t = take, t.id == id else { return nil }
        if let finishing = t.finishing { return await finishing.value }
        microphone.stop()
        t.router.close()
        t.timer.cancel()
        sink.yield(.finishing)
        let router = t.router, transcript = t.transcript, prepare = t.prepare
        let limits = self.limits, clock = self.clock
        let finishing = Task {
            await Self.settle(
                router: router, transcript: transcript, prepare: prepare, limits: limits, clock: clock,
                reachedTimeLimit: reachedTimeLimit)
        }
        t.finishing = finishing
        take = t
        let outcome = await finishing.value
        if take?.id == id { take = nil }
        return outcome
    }

    /// Waits for the recognizer to settle and decides the outcome.
    private static func settle(
        router: AudioRouter, transcript: TranscriptBox, prepare: Task<Result<Running, VoiceFailure>, Never>,
        limits: Limits, clock: any SessionClock, reachedTimeLimit: Bool
    ) async -> VoiceOutcome {
        defer { router.discard() }
        if router.stats.loudSeconds < limits.minimumSpeech {
            // Nothing said: no need to wait for the recognizer.
            abandon(prepare)
            return transcript.finish { _ in .nothingHeard }
        }
        guard let ready = await value(of: prepare, within: limits.readyTimeout, clock: clock) else {
            abandon(prepare)
            return transcript.finish { _ in .failed(.recognizerUnavailable) }
        }
        switch ready {
        case .failure(let failure):
            return transcript.finish { _ in .failed(failure) }
        case .success(let running):
            let budget = running.session.settleBudget ?? limits.finalizeBudget
            let ended = await value(of: running.reader, within: budget, clock: clock)
            if ended == nil {
                // Out of time: keep what was heard so far.
                await running.session.cancel()
            }
            return transcript.finish { text in
                if !text.isEmpty { return .heard(text, reachedTimeLimit: reachedTimeLimit) }
                return ended == false ? .failed(.recognitionFailed) : .nothingHeard
            }
        }
    }

    private static func abandon(_ prepare: Task<Result<Running, VoiceFailure>, Never>) {
        prepare.cancel()
        Task {
            if case .success(let running) = await prepare.value { await running.session.cancel() }
        }
    }
}

/// The text heard in one recording, and the single place that ends it: the
/// first `finish` decides the outcome and sends `.finished`; later
/// transcript updates and finishes change nothing. Events are sent under
/// the lock, so `.finished` is always the last one.
final class TranscriptBox: Sendable {
    private struct State {
        var text = TranscriptAccumulator()
        var lastSent = ""
        var outcome: VoiceOutcome?
    }

    private let state = Mutex(State())
    private let sink: AsyncStream<VoiceEvent>.Continuation
    private let onEnd: @Sendable () -> Void

    /// `onEnd` runs once, right after `.finished` is sent.
    init(sink: AsyncStream<VoiceEvent>.Continuation, onEnd: @escaping @Sendable () -> Void = {}) {
        self.sink = sink
        self.onEnd = onEnd
    }

    func apply(_ update: TranscriptUpdate) {
        state.withLock { s in
            guard s.outcome == nil else { return }
            s.text.apply(update)
            let text = s.text.text
            guard !text.isEmpty, text != s.lastSent else { return }
            s.lastSent = text
            sink.yield(.transcript(text))
        }
    }

    func finish(_ decide: (String) -> VoiceOutcome) -> VoiceOutcome {
        let (outcome, first) = state.withLock { s -> (VoiceOutcome, Bool) in
            if let outcome = s.outcome { return (outcome, false) }
            let outcome = decide(s.text.text)
            s.outcome = outcome
            s.text = TranscriptAccumulator()
            s.lastSent = ""
            sink.yield(.finished(outcome))
            return (outcome, true)
        }
        if first { onEnd() }
        return outcome
    }
}

/// The task's value, or nil when `seconds` of `clock` time pass first. The
/// task keeps running after a timeout; the caller decides what to do with it.
func value<T: Sendable>(of task: Task<T, Never>, within seconds: Double, clock: any SessionClock) async -> T? {
    await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
        let once = ResumeOnce(continuation)
        let timer = Task {
            do { try await clock.sleep(seconds: seconds) } catch { return }
            once.resume(nil)
        }
        Task {
            let result = await task.value
            timer.cancel()
            once.resume(result)
        }
    }
}

private final class ResumeOnce<T: Sendable>: Sendable {
    private let continuation: Mutex<CheckedContinuation<T?, Never>?>

    init(_ continuation: CheckedContinuation<T?, Never>) {
        self.continuation = Mutex(continuation)
    }

    func resume(_ value: T?) {
        let c = continuation.withLock { c -> CheckedContinuation<T?, Never>? in
            defer { c = nil }
            return c
        }
        c?.resume(returning: value)
    }
}
