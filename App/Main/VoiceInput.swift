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
    private weak var model: AppModel?
    private weak var launcher: AgentLauncher?
    private let vocabulary: SpeechVocabularySource
    private let sounds: PromptSounds?
    private var events: Task<Void, Never>?
    private(set) var active = false
    /// The microphone chosen in Settings, read by the capture at each start.
    private let microphone = MicrophoneChoice()
    var settings = VoiceSettings() {
        didSet { microphone.set(settings.microphoneUID) }
    }

    /// `commonWords`: the user's own words, read on every recording.
    init(
        model: AppModel, launcher: AgentLauncher, readAloud: ReadAloud?, neverLook: NeverLookGuard,
        sounds: PromptSounds?, commonWords: @escaping @Sendable () -> [String]
    ) {
        self.model = model
        self.launcher = launcher
        self.sounds = sounds
        let chosen = microphone
        push = PushToTalk(
            microphone: MicrophoneCapture(selection: { chosen.uid }), recognizer: SystemSpeechRecognizer(),
            observer: readAloud)
        vocabulary = SpeechVocabularySource(commonWords: commonWords, neverLook: neverLook)
        let stream = push.events
        events = Task { [weak self] in
            for await e in stream { self?.handle(e) }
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
        // "Follow system" is the system's language, never the interface language.
        let locale = SpeechLanguage.recognitionLocale(setting: settings.spokenLanguage)
        let push = push
        let vocabulary = vocabulary
        Task { await push.keyDown(locale: locale, context: { await vocabulary.words() }) }
    }

    func keyUp() {
        let push = push
        Task { _ = await push.keyUp() }
    }

    /// Esc while listening drops the recording.
    func cancel() {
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
