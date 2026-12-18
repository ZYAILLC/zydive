import AppCore
import AppKit
import Synchronization

/// The short prompt sounds: when the microphone opens, and when a
/// confirmation or a question waits for the user. Off with the "Prompt
/// sounds" switch in Settings, Voice.
public final class PromptSounds: Sendable {
    public enum Cue: String, Hashable, Sendable, CaseIterable {
        /// The microphone is open.
        case listening
        /// A confirmation or a question waits in the island.
        case attention
    }

    private let enabled = Mutex(true)
    private let player: @Sendable (Cue) -> Void

    /// - Parameter player: plays a cue; the system sounds by default.
    public init(player: @escaping @Sendable (Cue) -> Void = PromptSounds.systemSound) {
        self.player = player
    }

    public var isOn: Bool { enabled.withLock { $0 } }

    /// Follows the voice settings' switch.
    public func apply(_ settings: VoiceSettings) {
        enabled.withLock { $0 = settings.sounds }
    }

    /// Plays `cue` unless the switch is off.
    public func play(_ cue: Cue) {
        guard isOn else { return }
        player(cue)
    }

    /// The cue for an engine event, if it has one.
    public static func cue(for event: EngineEvent) -> Cue? {
        switch event {
        case .confirm, .question: .attention
        default: nil
        }
    }

    /// macOS's own short sounds, played on the main thread.
    public static let systemSound: @Sendable (Cue) -> Void = { cue in
        let name = cue == .listening ? "Tink" : "Glass"
        DispatchQueue.main.async { NSSound(named: NSSound.Name(name))?.play() }
    }
}
