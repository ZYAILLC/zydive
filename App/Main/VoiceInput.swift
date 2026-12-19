import AppCore
import Foundation
import MacBridge
import Synchronization

/// Hold-to-talk: the talk shortcut (or the island's microphone button)
/// opens the microphone, words heard so far show on the island, and on
/// release the text goes to the task like typed text. While a task runs,
/// the words go to it instead (stop, continue, or more to do).
@MainActor
final class VoiceInput {
    private let push: PushToTalk
    private let system = SystemSpeechRecognizer()
    private let chosen: ChosenRecognizer
    /// OpenAI recognition when it can be used now (OpenAI chosen in
    /// Settings, a key saved, the recording agreed to); nil otherwise, and
    /// this Mac's recognition listens alone.
    var cloudTranscriber: () -> CloudSpeechRecognizer.Transcribe? = { nil }
    private weak var model: AppModel?
    private weak var launcher: AgentLauncher?
    private let vocabulary: SpeechVocabularySource
    private let sounds: PromptSounds?
    private var events: Task<Void, Never>?
    private var stopToken: StopSwitch.Token?
    private(set) var active = false
    /// Listening ended, however it ended (released, stop, time limit,
    /// error): the talk key's gesture starts over.
    var onEnded: (() -> Void)?
    /// The microphone chosen in Settings, read by the capture at each start.
    private let microphone = MicrophoneChoice()
    var settings = VoiceSettings() {
        didSet { microphone.set(settings.microphoneUID) }
    }
    /// The interface language, read at each start: with "Follow system", a
    /// Chinese interface listens in Chinese.
    var interfaceLanguage: () -> String = { AppLanguage.default.rawValue }

    /// `commonWords`: the user's own words, read on every recording.
    init(
        model: AppModel, launcher: AgentLauncher, readAloud: ReadAloud?, neverLook: NeverLookGuard,
        sounds: PromptSounds?, commonWords: @escaping @Sendable () -> [String]
    ) {
        self.model = model
        self.launcher = launcher
        self.sounds = sounds
        let mic = microphone
        chosen = ChosenRecognizer(system)
        push = PushToTalk(
            microphone: MicrophoneCapture(selection: { mic.uid }), recognizer: chosen, observer: readAloud)
        vocabulary = SpeechVocabularySource(commonWords: commonWords, neverLook: neverLook)
        let stream = push.events
        events = Task { [weak self] in
            for await e in stream { self?.handle(e) }
        }
        // Esc twice, Stop and quitting drop a recording in progress.
        stopToken = StopSwitch.shared.register(.stopSpeech) { [weak self] in
            await MainActor.run { self?.cancel() }
        }
    }

    /// The microphone button: start, or finish when listening.
    func toggle() {
        if active { keyUp() } else { keyDown() }
    }

    func keyDown() {
        guard !active else { return }
        active = true
        launcher?.prepare()
        if settings.recognizer == .openai, let transcribe = cloudTranscriber() {
            chosen.use(CloudSpeechRecognizer(local: system, transcribe: transcribe))
        } else {
            chosen.use(system)
        }
        // "Follow system": a non-English interface language, else the system's.
        let locale = SpeechLanguage.recognitionLocale(setting: settings.spokenLanguage, interface: interfaceLanguage())
        let push = push
        let vocabulary = vocabulary
        Task { await push.keyDown(locale: locale, context: { await vocabulary.words() }) }
    }

    func keyUp() {
        let push = push
        Task { _ = await push.keyUp() }
    }

    /// Stop, the stop shortcut, Esc twice: drop the recording, send nothing.
    func cancel() {
        guard active else { return }
        let push = push
        Task { await push.cancel() }
    }

    private func handle(_ event: VoiceEvent) {
        guard let model else { return }
        let running = model.taskRunning
        switch event {
        case .listening:
            sounds?.play(.listening)
            if !running { model.apply(.state(.listening)) }
        case .transcript(let text):
            if !running { model.apply(.heard(text, final: false)) }
        case .level, .finishing:
            break
        case .finished(let outcome):
            active = false
            onEnded?()
            guard let text = outcome.request else {
                if !running { model.apply(.state(.idle)) }
                launcher?.relax()
                return
            }
            if running {
                launcher?.say(text)
            } else {
                model.apply(.heard(text, final: true))
                launcher?.nextRequestSpoken = true
                model.start(text, mode: model.draftMode, showHowTo: true)
            }
        }
    }
}

/// The microphone chosen in Settings, readable from the capture's thread.
final class MicrophoneChoice: Sendable {
    private let value = Mutex<String?>(nil)

    var uid: String? { value.withLock { $0 } }
    func set(_ uid: String?) { value.withLock { $0 = uid } }
}
