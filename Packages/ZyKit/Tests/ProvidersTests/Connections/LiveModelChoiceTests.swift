import AppCore
import Foundation
import Testing

@testable import Providers

/// The live conversation card of the Models page: which realtime models it
/// offers, and what choosing one (or Automatic) saves.
@MainActor @Suite struct LiveModelChoiceTests {
    @Test func onlyVendorsWithALiveBackendAndASavedKeyAreOffered() throws {
        let h = ModelsHarness()
        #expect(h.model.liveOptions.isEmpty, "no key, nothing to offer")
        try h.vault.save(try Secret("sk-test-live-0000000000000000"), for: "gemini")
        // A key for a vendor without a live backend offers nothing either.
        try h.vault.save(try Secret("sk-test-live-1111111111111111"), for: "anthropic")
        h.model.reloadKeys()
        #expect(h.model.liveOptions.map(\.id) == ["gemini/" + GeminiLiveOptions.defaultModel])
        try h.vault.save(try Secret("sk-test-live-2222222222222222"), for: "openai")
        h.model.reloadKeys()
        #expect(
            h.model.liveOptions.map(\.id)
                == OpenAIRealtimeOptions.knownModels.map { "openai/" + $0 } + ["gemini/" + GeminiLiveOptions.defaultModel])
        #expect(h.model.liveOptions.allSatisfy { !$0.verified }, "no real conversation has run yet")
    }

    @Test func choosingSavesItAndTheConversationUsesItAutomaticClearsIt() throws {
        let h = ModelsHarness()
        try h.vault.save(try Secret("sk-test-live-0000000000000000"), for: "openai")
        try h.vault.save(try Secret("sk-test-live-1111111111111111"), for: "gemini")
        h.model.reloadKeys()
        let gemini = try #require(h.model.liveOptions.first { $0.vendor == "gemini" })
        h.model.useForLive(gemini)
        #expect(h.store.current.liveModel == ModelChoice(vendor: "gemini", model: GeminiLiveOptions.defaultModel))
        #expect(h.model.liveChoice == gemini)
        // The conversation takes the user's choice over the first vendor with a key.
        let plan = LivePlan.choose(setting: h.store.current.liveModel, savedKeys: ["openai", "gemini"], defaults: LiveModels.defaults)
        #expect(plan == LivePlan(vendor: "gemini", model: GeminiLiveOptions.defaultModel))
        h.model.useForLive(nil)
        #expect(h.store.current.liveModel == nil)
        #expect(h.model.liveChoice == nil)
        let automatic = LivePlan.choose(setting: nil, savedKeys: ["openai", "gemini"], defaults: LiveModels.defaults)
        #expect(automatic == LivePlan(vendor: "openai", model: OpenAIRealtimeOptions.knownModels[0]))
    }

    @Test func aModelThatIsNotOfferedIsNotSaved() throws {
        let h = ModelsHarness()
        h.model.useForLive(ModelOption(vendor: "openai", model: "gpt-realtime-2.1", displayName: "x", seesImages: true, verified: false))
        #expect(h.store.current.liveModel == nil, "no key for it")
    }

    @Test func removingTheKeyForgetsTheLiveChoice() throws {
        let h = ModelsHarness()
        try h.vault.save(try Secret("sk-test-live-0000000000000000"), for: "openai")
        h.model.reloadKeys()
        let last = try #require(h.model.liveOptions.first { $0.model == OpenAIRealtimeOptions.knownModels.last })
        h.model.useForLive(last)
        #expect(h.store.current.liveModel?.vendor == "openai")
        h.model.removeKey("openai")
        #expect(h.store.current.liveModel == nil)
        #expect(h.model.liveOptions.isEmpty)
    }
}
