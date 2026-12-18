import AppCore
import Foundation
import Synchronization

/// Told when the user starts and stops talking to the app.
public protocol TalkObserver: Sendable {
    /// Called before the microphone opens.
    func talkStarted()
    /// Called once the recording is over, however it ended.
    func talkEnded()
}

/// Reads the task's messages aloud.
///
/// Off by default (the "Read answers aloud" setting). When on, only three
/// things are read, each as its first paragraph (`ReadAloudText`): `say`
/// messages, the `done` summary of a task that finished, and the answer
/// card. Steps, questions, confirmations, notices and failures are never
/// read. The voice follows the language of each text (`SpokenLanguage`,
/// `VoicePicker`); a voice chosen in Settings is used when it speaks that
/// language.
///
/// One text is read at a time. A text that arrives while another is being
/// read waits; a newer one replaces a text still waiting, so what is read
/// next is always the latest.
///
/// Stopping is immediate and works from any thread without waiting:
/// - the user starts talking (`talkStarted`, before the microphone opens,
///   so the app never hears itself; nothing new is read until `talkEnded`),
/// - every Esc (`stop(.escape)`, from the key tap's `onEscape`),
/// - the stop switch (`attach(to:)`: at the trip itself and again in the
///   stop sequence's speech stage; nothing is read while it stays tripped),
/// - a new task starting, the task being stopped, the setting turned off.
public final class ReadAloud: TalkObserver, Sendable {
    public enum StopReason: String, Hashable, Sendable {
        case userTalking = "user_talking"
        case escape
        case stopSwitch = "stop_switch"
        case newTask = "new_task"
        case taskStopped = "task_stopped"
        case turnedOff = "turned_off"
    }

    private struct State {
        var enabled = false
        var voiceIdentifier: String?
        /// The "speaking language" setting; nil follows the system.
        var spokenLanguage: String?
        /// Busy as last told to the busy observer.
        var reportedBusy = false
        var talking = false
        var current: UInt64?
        var waiting: Utterance?
        var lastID: UInt64 = 0
        /// Counts stops; a text prepared across a stop is dropped.
        var stops: UInt64 = 0
        var lastStop: StopReason?
        var stopSwitch: StopSwitch?
    }

    private let output: any SpeechOutput
    private let fallbackLanguage: @Sendable () -> String
    private let region: String?
    private let state = Mutex(State())
    private let busyObserver = Mutex<(@Sendable (Bool) -> Void)?>(nil)

    /// - Parameters:
    ///   - output: where the speech goes.
    ///   - fallbackLanguage: the language of text whose language cannot be
    ///     told (a single word, a number) when no speaking language is set:
    ///     the first of the system's languages. Not the app's own language
    ///     list, which follows the interface language.
    ///   - region: the user's region, to prefer voices with that accent.
    public init(
        output: any SpeechOutput,
        fallbackLanguage: @escaping @Sendable () -> String = { SpeechLanguage.systemLanguages().first ?? "en" },
        region: String? = Locale.current.region?.identifier
    ) {
        self.output = output
        self.fallbackLanguage = fallbackLanguage
        self.region = region
    }

    // MARK: - Settings

    /// Applies the voice settings. Turning reading off stops it at once.
    public func apply(_ settings: VoiceSettings) {
        let stopNow = state.withLock { s -> Bool in
            let wasOn = s.enabled
            s.enabled = settings.readAnswersAloud
            s.voiceIdentifier = settings.voiceIdentifier
            s.spokenLanguage = settings.spokenLanguage
            return wasOn && !s.enabled
        }
        if stopNow { stop(.turnedOff) }
    }

    public var isEnabled: Bool { state.withLock { $0.enabled } }

    /// Something is being read or waits to be read.
    public var isBusy: Bool { state.withLock { $0.current != nil || $0.waiting != nil } }

    /// Calls `observer` when reading starts (true) or ends (false), on the
    /// thread that changed it. Calls from different threads may arrive out
    /// of order: read `isBusy` for the current state.
    public func observeBusy(_ observer: @escaping @Sendable (Bool) -> Void) {
        busyObserver.withLock { $0 = observer }
    }

    /// The language of a text that does not tell its own: the speaking
    /// language when one is set, else the fallback.
    func languageWhenUnknown() -> String {
        let spoken = state.withLock { $0.spokenLanguage?.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let spoken, !spoken.isEmpty { return spoken }
        return fallbackLanguage()
    }

    /// Notes a change of `isBusy`, with the lock held; returns it for `report`.
    private static func busyChange(_ s: inout State) -> Bool? {
        let busy = s.current != nil || s.waiting != nil
        guard busy != s.reportedBusy else { return nil }
        s.reportedBusy = busy
        return busy
    }

    /// Tells the observer, outside the lock.
    private func report(_ change: Bool?) {
        guard let change, let observer = busyObserver.withLock({ $0 }) else { return }
        observer(change)
    }

    /// Why reading last stopped.
    public var lastStop: StopReason? { state.withLock { $0.lastStop } }

    // MARK: - Engine events

    /// Reads what should be read from one engine event, and stops reading
    /// when a new task starts or the task is stopped.
    public func handle(_ event: EngineEvent) {
        switch event {
        case .say(let text):
            read(text)
        case .answer(let card):
            read(card.body)
        case .draw(let op):
            if let text = ReadAloudText.answerText(fromDrawLine: op.line) { read(text) }
        case .finished(let outcome):
            if outcome.state == .done, let summary = outcome.summary {
                read(summary)
            } else if outcome.state == .stopped {
                stop(.taskStopped)
            }
        case .state(.starting):
            stop(.newTask)
        case .state(.listening):
            stop(.userTalking)
        case .state, .heard, .step, .confirm, .question, .notice, .paused, .target:
            break
        }
    }

    /// Reads the first paragraph of `text` when reading is on.
    public func read(_ text: String) {
        let ready = state.withLock { s -> (stops: UInt64, voice: String?)? in
            guard s.enabled, !s.talking, s.stopSwitch?.isStopped != true else { return nil }
            return (s.stops, s.voiceIdentifier)
        }
        guard let ready, let spoken = ReadAloudText.spoken(text) else { return }
        // Choosing the voice runs outside the lock; a stop meanwhile drops the text.
        let language = SpokenLanguage.detect(spoken) ?? languageWhenUnknown()
        let voice = VoicePicker.pick(
            language: language, voices: output.voices(), preferred: ready.voice,
            systemDefault: output.defaultVoice(for: language), region: region)
        let change = state.withLock { s -> Bool? in
            guard s.stops == ready.stops, s.enabled, !s.talking, s.stopSwitch?.isStopped != true else { return nil }
            s.lastID += 1
            let utterance = Utterance(id: s.lastID, text: spoken, voiceIdentifier: voice, language: language)
            if s.current == nil {
                start(utterance, in: &s)
            } else {
                s.waiting = utterance
            }
            return Self.busyChange(&s)
        }
        report(change)
    }

    /// Called with the lock held. `speak` returns at once and never calls
    /// back from inside, so holding the lock keeps start and stop in order.
    private func start(_ utterance: Utterance, in s: inout State) {
        s.current = utterance.id
        output.speak(utterance) { [weak self] id, _ in self?.ended(id) }
    }

    private func ended(_ id: UInt64) {
        let change = state.withLock { s -> Bool? in
            guard s.current == id else { return nil }
            s.current = nil
            if let next = s.waiting {
                s.waiting = nil
                start(next, in: &s)
            }
            return Self.busyChange(&s)
        }
        report(change)
    }

    // MARK: - Stopping

    /// Stops reading now and drops anything waiting. Any thread; never waits.
    /// True when something was being read or waiting.
    @discardableResult
    public func stop(_ reason: StopReason) -> Bool {
        let (busy, change) = state.withLock { s -> (Bool, Bool?) in
            let busy = s.current != nil || s.waiting != nil
            s.stops &+= 1
            s.current = nil
            s.waiting = nil
            s.lastStop = reason
            output.stopNow()
            return (busy, Self.busyChange(&s))
        }
        report(change)
        return busy
    }

    public func talkStarted() {
        state.withLock { $0.talking = true }
        stop(.userTalking)
    }

    public func talkEnded() {
        state.withLock { $0.talking = false }
    }

    /// Stops reading when `stopSwitch` trips: at once on the tripping
    /// thread, and again in the speech stage of the stop sequence. While it
    /// stays tripped nothing is read. Returns the tokens to remove.
    @discardableResult
    public func attach(to stopSwitch: StopSwitch) -> [StopSwitch.Token] {
        state.withLock { $0.stopSwitch = stopSwitch }
        let trip = stopSwitch.onTrip { [weak self] in self?.stop(.stopSwitch) }
        let stage = stopSwitch.register(.stopSpeech) { [weak self] in self?.stop(.stopSwitch) }
        return [trip, stage]
    }
}
