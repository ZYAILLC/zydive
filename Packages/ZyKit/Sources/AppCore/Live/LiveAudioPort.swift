import Foundation

/// The microphone and the speaker of a live conversation, as one port:
/// echo cancellation needs both in the same audio engine, so the model's
/// own voice is not heard back as the user talking.
///
/// The app's port is `LiveAudioEngine` (MacBridge); tests use recording
/// fakes. Audio stays in memory: nothing is written anywhere.
public protocol LiveAudioPort: AnyObject, Sendable {
    /// Opens the microphone and the speaker. `onAudio` receives the
    /// microphone as mono PCM16 little-endian at `inputRate`, in order, on
    /// any thread, until `stop()` returns. The model's voice is played at
    /// `outputRate` (mono PCM16 little-endian).
    func start(inputRate: Int, outputRate: Int, onAudio: @escaping @Sendable (Data) -> Void) throws

    /// Queues a piece of the model's voice behind what is already queued.
    func play(_ pcm: Data)

    /// Barge-in: everything queued stops sounding at once and is dropped.
    /// Pieces played afterwards sound normally.
    func interrupt()

    /// Closes the microphone and the speaker. When it returns, the
    /// microphone is released (no tap, the engine stopped) and no more audio
    /// is delivered. Safe to call more than once.
    func stop()

    /// True while the microphone is held in any way (the audio engine runs
    /// or a tap is installed on its input).
    var microphoneOpen: Bool { get }
}
