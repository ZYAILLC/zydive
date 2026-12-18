import Foundation
import Synchronization

/// Takes microphone audio from the moment the talk key goes down and passes
/// it to the recognizer, in order, without losing the start.
///
/// The microphone opens on key down, before the recognizer is ready (loading
/// the model takes a moment). Until a session is attached, audio is held in
/// a pre-roll buffer; `attach` feeds the held audio first and then switches
/// to feeding each chunk as it arrives, all under one lock, so no chunk is
/// lost or reordered at the switch. The pre-roll must cover at least
/// `minimumPreRoll` seconds (the length of a first word); it holds up to
/// `capacity` seconds, the whole recording limit, and past that drops the
/// newest audio, never the start.
///
/// Audio lives only here and in the recognizer: `discard()` drops it.
public final class AudioRouter: Sendable {
    /// The shortest stretch of speech before the recognizer is ready that
    /// must survive: a first word.
    public static let minimumPreRoll = 0.3

    /// What was heard, for the silence check.
    public struct Stats: Sendable, Equatable {
        /// Seconds of audio received.
        public var seconds = 0.0
        /// Seconds of audio at or above the silence level.
        public var loudSeconds = 0.0
        /// The loudest chunk's level (0...1).
        public var peakLevel = 0.0
    }

    private struct State {
        var preRoll: [AudioChunk] = []
        var preRollSeconds = 0.0
        var session: (any RecognitionSession)?
        var closed = false
        var discarded = false
        var stats = Stats()
        var sinceLevel = Double.infinity
    }

    private let state = Mutex(State())
    private let capacity: Double
    private let silenceLevel: Double
    private let levelInterval: Double
    private let onLevel: @Sendable (Double) -> Void

    /// - Parameters:
    ///   - capacity: seconds the pre-roll holds at most.
    ///   - silenceLevel: chunks below this level count as silence.
    ///   - levelInterval: report the level at most once per this many seconds of audio.
    public init(
        capacity: Double = 60, silenceLevel: Double = 0.2, levelInterval: Double = 0.05,
        onLevel: @escaping @Sendable (Double) -> Void = { _ in }
    ) {
        precondition(capacity >= Self.minimumPreRoll, "the pre-roll must hold at least a first word")
        self.capacity = capacity
        self.silenceLevel = silenceLevel
        self.levelInterval = levelInterval
        self.onLevel = onLevel
    }

    /// A chunk from the microphone.
    public func receive(_ chunk: AudioChunk) {
        guard !chunk.samples.isEmpty else { return }
        state.withLock { s in
            guard !s.closed, !s.discarded else { return }
            let level = chunk.level
            s.stats.seconds += chunk.duration
            if level >= silenceLevel { s.stats.loudSeconds += chunk.duration }
            s.stats.peakLevel = max(s.stats.peakLevel, level)
            if let session = s.session {
                session.feed(chunk)
            } else if s.preRollSeconds + chunk.duration <= capacity + 1e-9 {
                s.preRoll.append(chunk)
                s.preRollSeconds += chunk.duration
            }
            s.sinceLevel += chunk.duration
            if s.sinceLevel >= levelInterval {
                s.sinceLevel = 0
                onLevel(level)
            }
        }
    }

    /// The recognizer is ready: feed it everything held so far, then every
    /// new chunk. If the microphone already stopped, the session is told
    /// that the input is complete.
    public func attach(_ session: any RecognitionSession) {
        state.withLock { s in
            guard !s.discarded, s.session == nil else { return }
            for chunk in s.preRoll { session.feed(chunk) }
            s.preRoll = []
            s.preRollSeconds = 0
            s.session = session
            if s.closed { session.finishInput() }
        }
    }

    /// The microphone stopped: no more audio. An attached session settles
    /// what it heard.
    public func close() {
        state.withLock { s in
            guard !s.closed else { return }
            s.closed = true
            if !s.discarded { s.session?.finishInput() }
        }
    }

    /// Drops all held audio and the session; nothing more is fed.
    public func discard() {
        state.withLock { s in
            s.discarded = true
            s.closed = true
            s.preRoll = []
            s.preRollSeconds = 0
            s.session = nil
        }
    }

    public var stats: Stats { state.withLock { $0.stats } }

    /// Seconds of audio held while waiting for the recognizer.
    public var heldSeconds: Double { state.withLock { $0.preRollSeconds } }

    /// Chunks held while waiting for the recognizer.
    public var heldChunks: Int { state.withLock { $0.preRoll.count } }
}
