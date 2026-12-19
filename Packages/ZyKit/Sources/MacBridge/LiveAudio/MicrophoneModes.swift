import AVFoundation
import Foundation

/// The system's microphone modes (Standard, Voice Isolation, Wide
/// Spectrum). Voice Isolation keeps the voice near the microphone and turns
/// down the room, other voices included. Only the user can choose it, in the
/// system's own picker; it applies to audio taken with voice processing,
/// which a live conversation uses.
public enum MicrophoneModes {
    /// The user chose Voice Isolation for this app.
    public static var prefersVoiceIsolation: Bool { AVCaptureDevice.preferredMicrophoneMode == .voiceIsolation }

    /// Voice Isolation is in effect on the microphone in use.
    public static var voiceIsolationActive: Bool { AVCaptureDevice.activeMicrophoneMode == .voiceIsolation }

    /// Shows the system's microphone mode picker.
    public static func showPicker() { AVCaptureDevice.showSystemUserInterface(.microphoneModes) }
}
