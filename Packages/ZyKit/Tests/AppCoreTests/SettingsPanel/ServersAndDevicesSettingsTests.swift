import AppCore
import Foundation
import Testing

/// The servers the user added, where agy is, the microphone and the prompt
/// sounds: saved, read again at the next launch, and handed on.
@MainActor @Suite struct ServersAndDevicesSettingsTests {
    @Test func customServersAreSavedAndReadAgain() {
        let h = SettingsHarness()
        let lab = CustomEndpoint(address: "https://llm.example.org/v1", name: "Lab", seesImages: false)
        #expect(h.model.addCustomEndpoint(lab))
        #expect(h.saved.customEndpoints == [lab])
        // The same address again replaces it rather than adding a second.
        let renamed = CustomEndpoint(address: lab.address, name: "Lab 2")
        #expect(h.model.addCustomEndpoint(renamed))
        #expect(h.saved.customEndpoints == [renamed])
        h.model.removeCustomEndpoint(address: lab.address)
        #expect(h.saved.customEndpoints.isEmpty)
    }

    @Test func atMostTheLimitOfServersIsKept() {
        let h = SettingsHarness()
        for i in 0..<AppSettings.customEndpointLimit {
            #expect(h.model.addCustomEndpoint(CustomEndpoint(address: "https://s\(i).example.org", name: "")))
        }
        #expect(!h.model.addCustomEndpoint(CustomEndpoint(address: "https://more.example.org", name: "")))
        #expect(h.saved.customEndpoints.count == AppSettings.customEndpointLimit)
    }

    @Test func aServerSavedWithoutTheImagesFieldIsTakenToSeeImages() {
        let backend = MemorySettingsBackend([
            SettingsCodec.defaultsKey: Data(
                #"{"version":1,"settings":{"customEndpoints":[{"address":"https://llm.example.org/v1","name":"Lab"}]}}"#.utf8)
        ])
        #expect(SettingsStore(backend: backend).current.customEndpoints == [
            CustomEndpoint(address: "https://llm.example.org/v1", name: "Lab", seesImages: true)
        ])
    }

    @Test func onlyAnAbsoluteAgyPathIsKept() {
        let h = SettingsHarness()
        h.model.setAgyPath("  /opt/tools/agy \n")
        #expect(h.saved.agyPath == "/opt/tools/agy")
        h.model.setAgyPath("agy")
        #expect(h.saved.agyPath == nil)
        h.model.setAgyPath("/opt/tools/agy")
        h.model.setAgyPath(nil)
        #expect(h.saved.agyPath == nil)
    }

    @Test func microphoneAndPromptSoundsReachTheVoiceEffect() {
        let h = SettingsHarness()
        h.model.setMicrophone("usb-headset-1")
        h.model.setPromptSounds(false)
        #expect(h.saved.voice.microphoneUID == "usb-headset-1")
        #expect(!h.saved.voice.sounds)
        guard case .voice(let v)? = h.sink.last(.voice) else {
            Issue.record("the voice settings are handed on")
            return
        }
        #expect(v.microphoneUID == "usb-headset-1")
        #expect(!v.sounds)
        h.model.setMicrophone(nil)
        #expect(h.saved.voice.microphoneUID == nil)
    }
}
