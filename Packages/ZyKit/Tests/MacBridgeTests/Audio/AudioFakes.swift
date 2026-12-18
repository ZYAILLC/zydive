import AVFoundation
import AppCore
import Foundation
import Synchronization
import TestSupport

@testable import MacBridge

/// One ordered record of what happened, shared by the fakes, so a test can
/// check that the microphone opened before the recognizer was ready.
final class CallLog: Sendable {
    private let entries = Mutex<[String]>([])

    func add(_ entry: String) { entries.withLock { $0.append(entry) } }
    var all: [String] { entries.withLock { $0 } }

    func index(of entry: String) -> Int? { all.firstIndex(of: entry) }
}

/// A microphone that never opens a device. Chunks given at construction are
/// delivered inside `start` (audio that arrives the instant the key goes
/// down); tests deliver more with `speak`.
final class ScriptedMicrophone: MicrophoneSource {
    private struct State {
        var authorization: MicAuthorization
        var onAudio: (@Sendable (AudioChunk) -> Void)?
        var starts = 0
        var stops = 0
        var accessRequests = 0
        var failStart = false
    }

    private let state: Mutex<State>
    private let log: CallLog
    private let initial: [AudioChunk]

    init(authorization: MicAuthorization = .authorized, initial: [AudioChunk] = [], log: CallLog = CallLog()) {
        state = Mutex(State(authorization: authorization))
        self.initial = initial
        self.log = log
    }

    var authorization: MicAuthorization { state.withLock { $0.authorization } }

    func requestAccess() async -> Bool {
        state.withLock { $0.accessRequests += 1 }
        log.add("mic.requestAccess")
        return false
    }

    func start(_ onAudio: @escaping @Sendable (AudioChunk) -> Void) throws {
        let fail = state.withLock { s -> Bool in
            s.starts += 1
            if s.failStart { return true }
            s.onAudio = onAudio
            return false
        }
        if fail { throw MicrophoneError.unsupportedFormat }
        log.add("mic.start")
        for chunk in initial { onAudio(chunk) }
    }

    func stop() {
        let wasOpen = state.withLock { s -> Bool in
            let open = s.onAudio != nil
            s.onAudio = nil
            if open { s.stops += 1 }
            return open
        }
        if wasOpen { log.add("mic.stop") }
    }

    /// Audio arriving while the key is held. Ignored when the mic is closed.
    func speak(_ chunks: [AudioChunk]) {
        guard let onAudio = state.withLock({ $0.onAudio }) else { return }
        for chunk in chunks { onAudio(chunk) }
    }

    func failNextStart() { state.withLock { $0.failStart = true } }

    var isOpen: Bool { state.withLock { $0.onAudio != nil } }
    var starts: Int { state.withLock { $0.starts } }
    var stops: Int { state.withLock { $0.stops } }
    var accessRequests: Int { state.withLock { $0.accessRequests } }
}

/// A recognizer whose readiness the test controls. Its sessions record the
/// audio they are fed and "recognize" by script.
final class ScriptedRecognizer: SpeechRecognizing {
    enum Behavior: Sendable {
        /// On finishInput, send these final pieces, then end.
        case transcribe([String])
        /// Never end after finishInput (a recognizer that hangs).
        case hang
        /// Fail with this error from makeSession.
        case fail(VoiceFailure)
    }

    private struct State {
        var ready = false
        var waiters: [CheckedContinuation<Void, Never>] = []
        var sessions: [ScriptedSession] = []
        var locales: [String] = []
        var contexts: [[String]] = []
    }

    private let state = Mutex(State())
    private let log: CallLog
    let behavior: Behavior

    init(behavior: Behavior = .transcribe([]), readyAtOnce: Bool = false, log: CallLog = CallLog()) {
        self.behavior = behavior
        self.log = log
        if readyAtOnce { state.withLock { $0.ready = true } }
    }

    func makeSession(locale: Locale, contextualStrings: [String]) async throws -> any RecognitionSession {
        state.withLock { s in
            s.locales.append(locale.identifier)
            s.contexts.append(contextualStrings)
        }
        log.add("recognizer.loading")
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let now = state.withLock { s -> Bool in
                if s.ready { return true }
                s.waiters.append(c)
                return false
            }
            if now { c.resume() }
        }
        if case .fail(let failure) = behavior { throw failure }
        let session = ScriptedSession(behavior: behavior, log: log)
        state.withLock { $0.sessions.append(session) }
        log.add("recognizer.ready")
        return session
    }

    /// The model finished loading.
    func becomeReady() {
        let waiters = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.ready = true
            defer { s.waiters = [] }
            return s.waiters
        }
        for w in waiters { w.resume() }
    }

    var isLoading: Bool { state.withLock { !$0.waiters.isEmpty } }
    var session: ScriptedSession? { state.withLock { $0.sessions.last } }
    var locales: [String] { state.withLock { $0.locales } }
    var contexts: [[String]] { state.withLock { $0.contexts } }

    /// Waits (yielding) until makeSession is waiting for `becomeReady`.
    func waitUntilLoading() async -> Bool {
        for _ in 0..<100_000 {
            if isLoading { return true }
            await Task.yield()
        }
        return false
    }

    func waitForSession() async -> ScriptedSession? {
        for _ in 0..<100_000 {
            if let s = session { return s }
            await Task.yield()
        }
        return nil
    }
}

final class ScriptedSession: RecognitionSession {
    private struct State {
        var fed: [AudioChunk] = []
        var finished = false
        var cancelled = false
    }

    let transcripts: AsyncThrowingStream<TranscriptUpdate, any Error>
    private let output: AsyncThrowingStream<TranscriptUpdate, any Error>.Continuation
    private let state = Mutex(State())
    private let behavior: ScriptedRecognizer.Behavior
    private let log: CallLog

    init(behavior: ScriptedRecognizer.Behavior, log: CallLog) {
        self.behavior = behavior
        self.log = log
        (transcripts, output) = AsyncThrowingStream.makeStream(of: TranscriptUpdate.self)
    }

    func feed(_ chunk: AudioChunk) {
        state.withLock { s in
            precondition(!s.finished && !s.cancelled, "fed after the input ended")
            s.fed.append(chunk)
        }
    }

    func finishInput() {
        let first = state.withLock { s -> Bool in
            defer { s.finished = true }
            return !s.finished
        }
        guard first else { return }
        log.add("session.finishInput")
        if case .transcribe(let pieces) = behavior {
            for piece in pieces { output.yield(TranscriptUpdate(text: piece, isFinal: true)) }
            output.finish()
        }
    }

    func cancel() async {
        state.withLock { $0.cancelled = true }
        log.add("session.cancel")
        output.finish()
    }

    /// A guess while the user is still speaking.
    func guess(_ text: String) { output.yield(TranscriptUpdate(text: text, isFinal: false)) }
    func settle(_ text: String) { output.yield(TranscriptUpdate(text: text, isFinal: true)) }
    func fail() { output.finish(throwing: VoiceFailure.recognitionFailed) }

    var fed: [AudioChunk] { state.withLock { $0.fed } }
    var fedSamples: [Int16] { fed.flatMap(\.samples) }
    var finished: Bool { state.withLock { $0.finished } }
    var cancelled: Bool { state.withLock { $0.cancelled } }
}

/// Synthetic audio in the capture format.
enum Tone {
    /// `count` chunks of `chunk` seconds whose samples all equal
    /// `1000 + index` (about -30 dBFS, loud enough to count as speech), so a
    /// test can tell which chunk arrived where.
    static func numbered(_ count: Int, chunk: Double = 0.02, from first: Int = 0) -> [AudioChunk] {
        let per = Int(chunk * AudioChunk.captureSampleRate)
        return (first..<(first + count)).map { i in AudioChunk(samples: Array(repeating: Int16(1000 + i), count: per)) }
    }

    /// The chunk index encoded by `numbered`.
    static func index(of chunk: AudioChunk) -> Int? { chunk.samples.first.map { Int($0) - 1000 } }

    /// A 440 Hz tone of `seconds`, cut into `chunk`-second pieces.
    static func chunks(seconds: Double, chunk: Double = 0.02, amplitude: Double = 0.3) -> [AudioChunk] {
        let rate = AudioChunk.captureSampleRate
        let total = Int(seconds * rate)
        let per = max(1, Int(chunk * rate))
        var out: [AudioChunk] = []
        var i = 0
        while i < total {
            let n = min(per, total - i)
            let samples = (i..<(i + n)).map { k in
                Int16(amplitude * 32767 * sin(2 * .pi * 440 * Double(k) / rate))
            }
            out.append(AudioChunk(samples: samples))
            i += n
        }
        return out
    }

    /// Silence (or near-silence at `amplitude`), in chunks.
    static func silence(seconds: Double, chunk: Double = 0.02, amplitude: Double = 0) -> [AudioChunk] {
        let rate = AudioChunk.captureSampleRate
        let per = Int(chunk * rate)
        let count = Int((seconds / chunk).rounded())
        return (0..<count).map { c in
            AudioChunk(samples: (0..<per).map { k in
                amplitude == 0 ? 0 : Int16(amplitude * 32767 * sin(Double(c * per + k)))
            })
        }
    }
}

/// Collects push-to-talk events until `.finished`.
final class EventRecorder: Sendable {
    private final class Box: Sendable {
        let events = Mutex<[VoiceEvent]>([])
    }

    private let box = Box()
    private let task: Task<Void, Never>

    init(_ stream: AsyncStream<VoiceEvent>) {
        let box = self.box
        task = Task {
            for await event in stream { box.events.withLock { $0.append(event) } }
        }
    }

    var all: [VoiceEvent] { box.events.withLock { $0 } }

    var outcomes: [VoiceOutcome] {
        all.compactMap { if case .finished(let o) = $0 { return o } else { return nil } }
    }

    var transcripts: [String] {
        all.compactMap { if case .transcript(let t) = $0 { return t } else { return nil } }
    }

    /// Waits (yielding) until `count` `.finished` events arrived.
    func waitForOutcomes(_ count: Int = 1) async -> Bool {
        for _ in 0..<200_000 {
            if outcomes.count >= count { return true }
            await Task.yield()
        }
        return outcomes.count >= count
    }

    func stop() { task.cancel() }
}

/// Advances `clock` in small steps until `done()` is true; returns the clock
/// time at which it was first seen, or nil after `limit` seconds.
func advance(_ clock: ManualClock, until done: () async -> Bool, step: Double = 0.05, limit: Double) async -> Double? {
    for _ in 0..<200 { await Task.yield() }
    if await done() { return clock.now() }
    var moved = 0.0
    while moved < limit + 1e-9 {
        clock.advance(by: step)
        moved += step
        for _ in 0..<200 { await Task.yield() }
        if await done() { return clock.now() }
    }
    return nil
}
