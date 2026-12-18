import AppCore
import Foundation
import Synchronization
import Testing

@testable import MacBridge

/// The microphone chosen in Settings is the one capture opens, and the
/// prompt-sound switch is what decides whether a cue plays.
@Suite struct MicrophoneAndPromptSoundTests {
    static let devices = [
        InputDevice(uid: "BuiltInMicrophoneDevice", name: "MacBook Pro Microphone", deviceID: 51),
        InputDevice(uid: "usb-headset-1", name: "USB Headset", deviceID: 77),
    ]

    @Test func captureOpensTheChosenMicrophoneReadAtEveryStart() {
        let chosen = Mutex<String?>("usb-headset-1")
        let mic = MicrophoneCapture(selection: { chosen.withLock { $0 } }, devices: { Self.devices })
        #expect(mic.selectedDeviceID == 77)
        // Changed in Settings: the next start takes the new one.
        chosen.withLock { $0 = "BuiltInMicrophoneDevice" }
        #expect(mic.selectedDeviceID == 51)
        // None chosen, or one that was unplugged: the system default.
        chosen.withLock { $0 = nil }
        #expect(mic.selectedDeviceID == nil)
        chosen.withLock { $0 = "gone-device" }
        #expect(mic.selectedDeviceID == nil)
        // A capture made without a selection keeps its fixed device.
        #expect(MicrophoneCapture(deviceID: 9).selectedDeviceID == 9)
        #expect(MicrophoneCapture().selectedDeviceID == nil)
    }

    @Test func theDeviceListHasOneEntryPerUIDWithAName() {
        // Reading the list opens no device.
        let list = InputDevices.list()
        #expect(Set(list.map(\.uid)).count == list.count)
        #expect(list.allSatisfy { !$0.uid.isEmpty && !$0.name.isEmpty })
        for d in list { #expect(InputDevices.deviceID(for: d.uid, in: list) == d.deviceID) }
    }

    @Test func promptSoundsPlayOnlyWhileTheSwitchIsOn() {
        let played = Mutex<[PromptSounds.Cue]>([])
        let sounds = PromptSounds { cue in played.withLock { $0.append(cue) } }
        sounds.play(.listening)
        var voice = VoiceSettings()
        voice.sounds = false
        sounds.apply(voice)
        sounds.play(.listening)
        sounds.play(.attention)
        voice.sounds = true
        sounds.apply(voice)
        sounds.play(.attention)
        #expect(played.withLock { $0 } == [.listening, .attention])
    }

    @Test func aWaitingConfirmationOrQuestionHasACue() {
        let q = QuestionRequest(question: "Which one?", options: [])
        #expect(PromptSounds.cue(for: .question(q)) == .attention)
        #expect(PromptSounds.cue(for: .state(.working)) == nil)
        #expect(PromptSounds.cue(for: .say("hi")) == nil)
    }

    @MainActor @Test func theSettingsSwitchReachesTheSounds() {
        let played = Mutex(0)
        let sounds = PromptSounds { _ in played.withLock { $0 += 1 } }
        let router = SettingsEffectRouter()
        router.promptSounds = sounds
        var voice = VoiceSettings()
        voice.sounds = false
        _ = router.apply(.voice(voice))
        #expect(!sounds.isOn)
        sounds.play(.attention)
        #expect(played.withLock { $0 } == 0)
        voice.sounds = true
        _ = router.apply(.voice(voice))
        sounds.play(.attention)
        #expect(played.withLock { $0 } == 1)
    }
}
