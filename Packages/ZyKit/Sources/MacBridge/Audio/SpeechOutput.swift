import AVFoundation
import Foundation
import Synchronization

/// One piece of text to read.
public struct Utterance: Hashable, Sendable {
    /// Increases with every utterance of one `ReadAloud`.
    public let id: UInt64
    public let text: String
    /// The voice; nil leaves it to the system's default for `language`.
    public let voiceIdentifier: String?
    /// BCP 47 language of the text (`en`, `zh-Hans`, ...).
    public let language: String

    public init(id: UInt64, text: String, voiceIdentifier: String?, language: String) {
        self.id = id
        self.text = text
        self.voiceIdentifier = voiceIdentifier
        self.language = language
    }
}

/// Where spoken text goes. `SystemSpeechOutput` is the real one; tests use
/// a recording fake.
public protocol SpeechOutput: Sendable {
    /// The installed voices.
    func voices() -> [SpeechVoice]

    /// The system's default voice for a language (`AVSpeechSynthesisVoice(language:)`).
    func defaultVoice(for language: String) -> String?

    /// Starts reading `utterance`. Returns at once without waiting for the
    /// voice to load. `ended` is called exactly once, later and never from
    /// inside `speak` or `stopNow`: `true` when the utterance was read to
    /// the end, `false` when it was stopped or could not start.
    func speak(_ utterance: Utterance, ended: @escaping @Sendable (_ id: UInt64, _ completed: Bool) -> Void)

    /// Stops reading at once, mid-word, and drops every utterance not yet
    /// started. Callable from any thread (the key tap, the stop switch);
    /// never blocks.
    func stopNow()
}

/// Reads with `AVSpeechSynthesizer`.
///
/// Every call to the synthesizer runs on one private serial queue, so
/// `speak` and `stopNow` return at once even while the first utterance
/// loads its voice. `stopNow` also marks every utterance handed over so far
/// as stopped before it queues the stop, so one that is still waiting on
/// the queue never starts.
///
/// The synthesizer reports the end of an utterance on the main queue, and
/// may do so after this object is gone; its delegate is a separate relay
/// that holds this object weakly and is kept until the synthesizer was
/// stopped and detached on the main queue.
public final class SystemSpeechOutput: SpeechOutput, @unchecked Sendable {
    // @unchecked: the synthesizer, `running` and `voicesObserver` (set once
    // in init) are touched only on `queue` or in init/deinit; the delegate
    // relay hops to `queue`; the rest is atomics and locks.
    private let synthesizer = AVSpeechSynthesizer()
    private let relay = SpeechDelegateRelay()
    private let queue = DispatchQueue(label: "speech-output", qos: .userInitiated)
    /// Where `ended` is called, so a caller holding its own lock in
    /// `speak` or `stopNow` is never called back into it.
    private let callbacks = DispatchQueue(label: "speech-output.callbacks", qos: .userInitiated)
    private let volume: Float
    /// Utterances with an id up to this one were stopped.
    private let stoppedThrough = Atomic<UInt64>(0)
    /// The highest id handed to `speak`.
    private let lastHanded = Atomic<UInt64>(0)
    /// Spoken utterances by object, on `queue` only.
    private var running: [ObjectIdentifier: (id: UInt64, ended: @Sendable (UInt64, Bool) -> Void)] = [:]
    private let voiceCache = Mutex<[SpeechVoice]?>(nil)
    private var voicesObserver: (any NSObjectProtocol)?

    /// - Parameter volume: 0...1; tests read at 0 so nothing is heard.
    public init(volume: Float = 1) {
        self.volume = volume
        relay.owner = self
        synthesizer.delegate = relay
        voicesObserver = NotificationCenter.default.addObserver(
            forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil, queue: nil
        ) { [weak self] _ in self?.voiceCache.withLock { $0 = nil } }
    }

    deinit {
        if let voicesObserver { NotificationCenter.default.removeObserver(voicesObserver) }
        // Every block on `queue` holds this object, so none is left. Stop and
        // detach on the main queue, where the synthesizer calls its
        // delegate; the relay lives until then.
        let parting = Parting(synthesizer: synthesizer, relay: relay)
        DispatchQueue.main.async { parting.end() }
    }

    public func voices() -> [SpeechVoice] {
        if let cached = voiceCache.withLock({ $0 }) { return cached }
        let list = AVSpeechSynthesisVoice.speechVoices().map { v in
            SpeechVoice(
                identifier: v.identifier, name: v.name, language: v.language, quality: v.quality.rawValue,
                isNovelty: v.voiceTraits.contains(.isNoveltyVoice), isPersonal: v.voiceTraits.contains(.isPersonalVoice))
        }
        voiceCache.withLock { $0 = list }
        return list
    }

    public func defaultVoice(for language: String) -> String? {
        AVSpeechSynthesisVoice(language: SpokenLanguage.speechLocale(for: language))?.identifier
    }

    /// The synthesizer is producing sound. Waits for calls already queued
    /// (for tests and diagnostics, not for the stop path).
    public var isSpeaking: Bool { queue.sync { synthesizer.isSpeaking } }

    public func speak(_ utterance: Utterance, ended: @escaping @Sendable (UInt64, Bool) -> Void) {
        _ = lastHanded.max(utterance.id, ordering: .sequentiallyConsistent)
        let volume = self.volume
        queue.async { [self] in
            guard utterance.id > stoppedThrough.load(ordering: .sequentiallyConsistent) else {
                callbacks.async { ended(utterance.id, false) }
                return
            }
            let u = AVSpeechUtterance(string: utterance.text)
            u.voice =
                utterance.voiceIdentifier.flatMap { AVSpeechSynthesisVoice(identifier: $0) }
                ?? AVSpeechSynthesisVoice(language: SpokenLanguage.speechLocale(for: utterance.language))
            u.volume = volume
            // Loading the voice can take a while; a stop that came in
            // meanwhile wins, and the utterance never starts.
            guard utterance.id > stoppedThrough.load(ordering: .sequentiallyConsistent) else {
                callbacks.async { ended(utterance.id, false) }
                return
            }
            running[ObjectIdentifier(u)] = (utterance.id, ended)
            synthesizer.speak(u)
            // A stop that came in while `speak` ran: silence it now rather
            // than when the stop's own block gets the queue (which still
            // reports the end, once).
            if utterance.id <= stoppedThrough.load(ordering: .sequentiallyConsistent) {
                synthesizer.stopSpeaking(at: .immediate)
            }
        }
    }

    /// Runs `body` with the private queue held, so nothing queued by `speak`
    /// or `stopNow` runs until `body` returns. For tests: makes the order of
    /// queued work certain on a busy machine.
    func withQueueHeld(_ body: () -> Void) {
        queue.suspend()
        defer { queue.resume() }
        body()
    }

    public func stopNow() {
        _ = stoppedThrough.max(lastHanded.load(ordering: .sequentiallyConsistent), ordering: .sequentiallyConsistent)
        queue.async { [self] in
            synthesizer.stopSpeaking(at: .immediate)
            // The delegate reports the cancel too; whichever comes first ends it.
            let all = running
            running = [:]
            for (_, r) in all { callbacks.async { r.ended(r.id, false) } }
        }
    }

    fileprivate func finished(_ u: AVSpeechUtterance, completed: Bool) {
        let key = ObjectIdentifier(u)
        queue.async { [self] in
            guard let r = running.removeValue(forKey: key) else { return }
            callbacks.async { r.ended(r.id, completed) }
        }
    }
}

/// The synthesizer's delegate; forwards to its owner while the owner exists.
private final class SpeechDelegateRelay: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    // @unchecked: `owner` is set once, before the synthesizer can call back.
    weak var owner: SystemSpeechOutput?

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        owner?.finished(utterance, completed: true)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        owner?.finished(utterance, completed: false)
    }
}

/// A synthesizer whose owner is gone, kept until it is stopped and detached.
private struct Parting: @unchecked Sendable {
    // @unchecked: used once, on the main queue, after the owner is gone.
    let synthesizer: AVSpeechSynthesizer
    let relay: SpeechDelegateRelay

    func end() {
        synthesizer.stopSpeaking(at: .immediate)
        synthesizer.delegate = nil
        withExtendedLifetime(relay) {}
    }
}
