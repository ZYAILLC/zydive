import Foundation
import Testing

@testable import AppCore

/// The General page's custom instructions, memory and history retention,
/// and "Other AI tools" in Safety and privacy, through the settings model to
/// what uses them: the context sent with a request, what is remembered,
/// what History keeps, and the effect that turns the MCP service on or off.
@MainActor @Suite struct PersonalAndHistorySettingsTests {
    @Test func customInstructionsAreSavedCutToTheLimitAndGoWithTheNextRequest() throws {
        let tmp = TempFolder()
        defer { tmp.cleanUp() }
        let h = SettingsHarness()
        let personal = PersonalData(directory: DataDirectory(url: tmp.sub("data")))
        h.model.setCustomInstructions("Reply in short sentences.")
        #expect(h.saved.customInstructions == "Reply in short sentences.")
        #expect(personal.context(settings: h.model.settings).preferences.customInstructions == "Reply in short sentences.")
        h.model.setCustomInstructions(String(repeating: "x", count: AppSettings.customInstructionsLimit + 300))
        #expect(h.saved.customInstructions.count == AppSettings.customInstructionsLimit)
        h.model.setCustomInstructions("")
        #expect(personal.context(settings: h.model.settings).preferences.customInstructions.isEmpty)
    }

    @Test func memoryOffRemembersNothingAndSendsNothingRemembered() throws {
        let tmp = TempFolder()
        defer { tmp.cleanUp() }
        let h = SettingsHarness { $0.update { $0.onboardingDone = true } }
        let personal = PersonalData(directory: DataDirectory(url: tmp.sub("data")))
        #expect(h.model.settings.memoryEnabled, "on by default")
        #expect(personal.remember("I always use metric units", origin: .user, mode: .background, settings: h.model.settings))
        #expect(!personal.context(settings: h.model.settings).preferences.memory.isEmpty)
        h.model.setMemoryEnabled(false)
        #expect(!h.saved.memoryEnabled)
        #expect(personal.context(settings: h.model.settings).preferences.memory.isEmpty, "nothing remembered is sent")
        #expect(!personal.remember("Open Notes", origin: .user, mode: .background, settings: h.model.settings))
        h.model.setMemoryEnabled(true)
        #expect(!personal.context(settings: h.model.settings).preferences.memory.isEmpty, "kept while off")
    }

    @Test func historyFollowsTheRetentionChosenOnThePage() async throws {
        let h = SettingsHarness()
        #expect(h.model.settings.historyRetention == .days30, "30 days by default")
        let clock = StepDate()
        let history = HistoryStore(directory: nil, retention: h.store.current.historyRetention, now: { clock.now })
        // The app's wiring: History follows every saved change.
        let changes = h.store.changes()
        let follow = Task { @MainActor in
            for await s in changes { history.setRetention(s.historyRetention) }
        }
        defer { follow.cancel() }
        history.add(HistoryFixtures.record("Old task", at: clock.now.addingTimeInterval(-10 * 86_400)))
        history.add(HistoryFixtures.record("New task", at: clock.now.addingTimeInterval(-3600)))
        #expect(history.records.count == 2)

        h.model.setHistoryRetention(.days7)
        #expect(h.saved.historyRetention == .days7)
        #expect(await poll { history.records.map(\.request) == ["New task"] }, "older than 7 days goes")

        h.model.setHistoryRetention(.forever)
        #expect(await poll { history.retention == .forever })
        history.add(HistoryFixtures.record("Ancient task", at: clock.now.addingTimeInterval(-400 * 86_400)))
        #expect(history.records.count == 2, "kept forever")

        h.model.setHistoryRetention(.off)
        #expect(await poll { history.retention == .off })
        #expect(await poll { history.records.isEmpty }, "Don't save empties History")
        history.add(HistoryFixtures.record("Another task", at: clock.now))
        #expect(history.records.isEmpty, "and keeps nothing new")
    }

    @Test func otherAIToolsTurnOnOnlyAfterTheNoticeAndOffAtOnce() {
        let h = SettingsHarness()
        #expect(h.sink.last(.otherAITools) == .otherAITools(enabled: false), "off by default")
        h.sink.applied.removeAll()
        guard case .needsConfirmation(let lines) = h.model.setOtherAIToolsEnabled(true) else {
            Issue.record("turned on without the notice")
            return
        }
        #expect(lines.first?.key == "settings.safety.otherTools.onNotice.title")
        #expect(h.sink.applied.isEmpty, "nothing changes before the user's own Turn on")
        #expect(!h.saved.otherAIToolsEnabled)
        h.model.confirmOtherAIToolsOn()
        #expect(h.sink.applied == [.otherAITools(enabled: true)])
        #expect(h.saved.otherAIToolsEnabled)
        // Already on: no notice again.
        #expect(h.model.setOtherAIToolsEnabled(true) == .applied)
        #expect(h.model.setOtherAIToolsEnabled(false) == .applied)
        #expect(h.sink.last(.otherAITools) == .otherAITools(enabled: false))
        #expect(!h.saved.otherAIToolsEnabled)
    }

    /// Polls on the main actor until `condition` holds (at most 200 turns).
    func poll(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }
}

/// A saved routine starts by its name.
@MainActor @Suite struct RoutineMatchTests {
    let clock = StepDate()

    @Test func aRoutineStartsByItsNameAloneOrAfterRun() throws {
        let s = RoutineStore(directory: nil)
        let r = try s.save(HistoryFixtures.record("Sort the screenshots on the desktop by date", at: clock.now), name: "Tidy desktop")
        for said in ["Tidy desktop", "tidy desktop.", "  Run tidy desktop ", "运行Tidy desktop", "执行 tidy desktop。"] {
            #expect(s.match(said)?.id == r.id, "\(said)")
        }
        for said in ["Tidy desktop now", "please tidy desktop", "Tidy", "", "run"] {
            #expect(s.match(said) == nil, "\(said)")
        }
    }
}
