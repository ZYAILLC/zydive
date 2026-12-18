import AppCore
import MacBridge

/// Interface text for push-to-talk and the speech model, from the codes
/// MacBridge reports. Keys live in `Voice.xcstrings`.
@MainActor
enum VoiceText {
    /// Shown while the talk key is held.
    static var listening: String { L10n.shared("voice.listening") }

    /// The button that starts the model download.
    static var downloadModel: String { L10n.shared("voice.model.download") }

    /// Shown with the download progress: voice is not ready yet, typing is.
    static var typeWhileDownloading: String { L10n.shared("voice.model.typeInstead") }

    /// What to tell the user when a recording ends; nil when the text goes
    /// straight to the request and nothing needs saying.
    static func message(for outcome: VoiceOutcome) -> String? {
        switch outcome {
        case .heard(_, let reachedTimeLimit):
            return reachedTimeLimit ? L10n.shared("voice.outcome.timeLimit", Int(PushToTalk.Limits.standard.maxDuration)) : nil
        case .nothingHeard:
            return L10n.shared("voice.outcome.nothingHeard")
        case .cancelled:
            return nil
        case .failed(let failure):
            return message(for: failure)
        }
    }

    static func message(for failure: VoiceFailure) -> String {
        switch failure {
        case .microphonePermissionNeeded: L10n.shared("voice.failure.microphonePermissionNeeded")
        case .microphoneDenied: L10n.shared("voice.failure.microphoneDenied", Brand.appName)
        case .microphoneUnavailable: L10n.shared("voice.failure.microphoneUnavailable")
        case .unsupportedLanguage: L10n.shared("voice.failure.unsupportedLanguage")
        case .modelNotInstalled: L10n.shared("voice.failure.modelNotInstalled")
        case .recognizerUnavailable: L10n.shared("voice.failure.recognizerUnavailable")
        case .recognitionFailed: L10n.shared("voice.failure.recognitionFailed")
        }
    }

    /// The speech model's state for settings and the island.
    static func message(for state: SpeechModelState) -> String {
        switch state {
        case .checking: L10n.shared("voice.model.checking")
        case .unsupported: L10n.shared("voice.model.unsupported")
        case .notInstalled: L10n.shared("voice.model.notInstalled", Brand.appName)
        case .downloading(let fraction):
            if let fraction {
                L10n.shared("voice.model.downloadingPercent", Int((fraction * 100).rounded(.down)))
            } else {
                L10n.shared("voice.model.downloading")
            }
        case .installed: L10n.shared("voice.model.installed")
        case .failed: L10n.shared("voice.model.failed")
        }
    }
}
