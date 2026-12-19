import AppCore
import Foundation
import Testing

/// Records every effect the settings hand to the rest of the app.
@MainActor
final class RecordingEffects: SettingsEffectSink {
    var applied: [SettingsEffect] = []
    var shortcutNotices: [ShortcutNotice] = []

    func apply(_ effect: SettingsEffect) -> [ShortcutNotice] {
        applied.append(effect)
        return effect.group == .shortcuts ? shortcutNotices : []
    }

    /// The last effect of `group`.
    func last(_ group: SettingsEffect.Group) -> SettingsEffect? {
        applied.last { $0.group == group }
    }

    func count(_ group: SettingsEffect.Group) -> Int {
        applied.filter { $0.group == group }.count
    }
}

/// A login item and system shortcuts under the test's control.
@MainActor
final class FakeSystem: SettingsSystem {
    var opensAtLogin = false
    /// macOS refuses to change the login item.
    var refuse = false
    var calls: [Bool] = []
    var state = SystemShortcutState(symbolicHotKeys: nil, keyboardSources: 1)

    func setOpensAtLogin(_ on: Bool) -> Bool {
        calls.append(on)
        if !refuse { opensAtLogin = on }
        return opensAtLogin
    }

    func shortcutState() -> SystemShortcutState { state }
}

@MainActor
struct SettingsHarness {
    let backend = MemorySettingsBackend()
    let store: SettingsStore
    let sink = RecordingEffects()
    let system = FakeSystem()
    let model: SettingsModel

    init(_ prepare: (SettingsStore) -> Void = { _ in }, system configure: (FakeSystem) -> Void = { _ in }) {
        store = SettingsStore(backend: backend)
        prepare(store)
        configure(system)
        model = SettingsModel(store: store, reactor: SettingsReactor(sink: sink), system: system)
    }

    /// The settings as a fresh launch would read them.
    var saved: AppSettings { SettingsStore(backend: backend).current }
}

/// Every control the settings window shows changes the saved settings and
/// reaches the part of the app that uses it, through the settings model.
@MainActor @Suite struct SettingsModelTests {
    @Test func everyEffectIsAppliedOnceAtStart() {
        let h = SettingsHarness()
        #expect(Set(h.sink.applied.map(\.group)) == Set(SettingsEffect.Group.allCases))
        #expect(h.sink.applied.count == SettingsEffect.Group.allCases.count)
    }

    @Test func aChangeAppliesOnlyWhatChanged() {
        let h = SettingsHarness()
        h.sink.applied.removeAll()
        h.model.setShowMenuBarIcon(false)
        #expect(h.sink.applied == [.menuBarIcon(visible: false)])
        // The same value again applies nothing.
        h.model.setShowMenuBarIcon(false)
        #expect(h.sink.applied.count == 1)
        #expect(h.saved.showMenuBarIcon == false)
    }

    @Test func generalSettingsTakeEffectAndAreSaved() {
        let h = SettingsHarness()
        h.model.setLanguage(.simplifiedChinese)
        #expect(h.sink.last(.language) == .language(.simplifiedChinese))
        h.model.setAppearance(.dark)
        #expect(h.sink.last(.appearance) == .appearance(.dark))
        h.model.setIslandScreen(.main)
        #expect(h.sink.last(.islandScreen) == .islandScreen(.main))
        h.model.setShowMenuBarIcon(false)
        #expect(h.sink.last(.menuBarIcon) == .menuBarIcon(visible: false))

        let saved = h.saved
        #expect(saved.language == .simplifiedChinese)
        #expect(saved.appearance == .dark)
        #expect(saved.islandScreen == .main)
        #expect(saved.showMenuBarIcon == false)
    }

    @Test func openAtLoginAsksTheSystemAndShowsWhatItSays() {
        let h = SettingsHarness()
        h.model.setOpensAtLogin(true)
        #expect(h.system.calls == [true])
        #expect(h.model.opensAtLogin)
        #expect(!h.model.loginItemFailed)

        h.system.refuse = true
        h.model.setOpensAtLogin(false)
        #expect(h.model.opensAtLogin, "macOS refused: the switch stays on")
        #expect(h.model.loginItemFailed)
    }

    @Test func takeOverMustBeAllowedBeforeItIsTheDefault() {
        let h = SettingsHarness()
        #expect(!h.model.setDefaultMode(.takeover))
        #expect(h.model.settings.defaultMode == .background)

        h.model.setAllowTakeover(true)
        #expect(h.sink.last(.takeover) == .takeover(TakeoverPermission(allowed: true, tolerance: .standard)))
        #expect(h.model.setDefaultMode(.takeover))
        #expect(h.sink.last(.defaultMode) == .defaultMode(.takeover))

        // Not allowed any more: the default goes back to background.
        h.model.setAllowTakeover(false)
        #expect(h.model.settings.defaultMode == .background)
        #expect(h.sink.last(.defaultMode) == .defaultMode(.background))
        #expect(h.sink.last(.takeover) == .takeover(TakeoverPermission(allowed: false, tolerance: .standard)))
    }

    @Test func aStoredTakeOverDefaultWithoutPermissionStartsInBackground() {
        let h = SettingsHarness { store in
            store.update { $0.defaultMode = .takeover }
        }
        #expect(h.sink.last(.defaultMode) == .defaultMode(.background))
    }

    /// Guide mode is offered everywhere: the island's mode switch, the
    /// default-mode setting, a stored choice, and a history task run again.
    @Test func guideModeIsOfferedNowThatItPointsThingsOut() {
        #expect(RunMode.guideOffered)
        #expect(RunMode.islandCycle == [.background, .takeover, .dryRun, .guide])
        #expect(RunMode.defaultModeChoices(allowTakeover: true) == [.dryRun, .background, .takeover, .guide])
        #expect(RunMode.defaultModeChoices(allowTakeover: false) == [.dryRun, .background, .guide])
        #expect(RunMode.guide.offeredOrDryRun == .guide)
        #expect(!RunMode.guide.performsInput)

        let h = SettingsHarness()
        #expect(h.model.setDefaultMode(.guide))
        #expect(h.model.settings.defaultMode == .guide)
        #expect(h.sink.last(.defaultMode) == .defaultMode(.guide))

        let stored = SettingsHarness { store in
            store.update { $0.defaultMode = .guide }
        }
        #expect(stored.model.settings.effectiveDefaultMode == .guide)
        #expect(stored.sink.last(.defaultMode) == .defaultMode(.guide))

        let explained = HistoryFixtures.record("how do I set a fixed IP", at: Date(), mode: .guide)
        #expect(HistoryRerun(explained)?.mode == .guide)
    }

    @Test func sensitivityChangesTheTakeoverTolerance() {
        let h = SettingsHarness()
        h.model.setAllowTakeover(true)
        h.model.setTakeoverSensitivity(.high)
        #expect(h.sink.last(.takeover) == .takeover(TakeoverPermission(allowed: true, tolerance: .sensitive)))
        h.model.setTakeoverSensitivity(.low)
        #expect(h.sink.last(.takeover) == .takeover(TakeoverPermission(allowed: true, tolerance: .assistive)))
    }

    @Test func turningAskMeFirstOffNeedsTheNoticeFirst() {
        let h = SettingsHarness()
        h.sink.applied.removeAll()
        let answer = h.model.setAskMeFirst(false)
        guard case .needsConfirmation(let lines) = answer else {
            Issue.record("turning it off must show the notice first")
            return
        }
        #expect(lines == AskMeFirst.offNotice)
        #expect(h.model.settings.askMeFirst, "nothing changes before the user confirms")
        #expect(h.sink.applied.isEmpty)

        h.model.confirmAskMeFirstOff()
        #expect(!h.model.settings.askMeFirst)
        #expect(h.sink.last(.safety) == .safety(SafetySettings(askMeFirst: false, judgeDecides: true, judgeTimeout: 5, confirmTimeout: 30)))

        // Turning it back on needs no notice.
        #expect(h.model.setAskMeFirst(true) == .applied)
        #expect(h.sink.last(.safety) == .safety(SafetySettings(askMeFirst: true, judgeDecides: true, judgeTimeout: 5, confirmTimeout: 30)))
    }

    @Test func theWaitIsOneOfTheOfferedChoices() {
        let h = SettingsHarness()
        h.model.setConfirmWait(60)
        #expect(h.sink.last(.safety) == .safety(SafetySettings(askMeFirst: true, judgeDecides: true, judgeTimeout: 5, confirmTimeout: 60)))
        h.model.setConfirmWait(5)
        #expect(h.model.settings.confirmWaitSeconds == 60)
        #expect(h.saved.confirmWaitSeconds == 60)
    }

    @Test func sharedAreaAndNeverLookAppsReachCapture() {
        let h = SettingsHarness()
        h.model.setShareScope(.app(bundleID: "com.apple.Notes"))
        #expect(
            h.sink.last(.capture)
                == .capture(CaptureSettings(shareScope: .app(bundleID: "com.apple.Notes"), neverLookApps: nil)))

        let defaults = ["com.bitwarden.desktop", "com.apple.Passwords"]
        #expect(h.model.neverLookApps(defaults: defaults) == defaults.sorted())
        h.model.addNeverLookApp("com.example.Bank", defaults: defaults)
        #expect(
            h.model.settings.neverLookApps == ["com.apple.Passwords", "com.bitwarden.desktop", "com.example.Bank"])
        h.model.removeNeverLookApp("com.bitwarden.desktop", defaults: defaults)
        #expect(h.model.settings.neverLookApps == ["com.apple.Passwords", "com.example.Bank"])
        #expect(
            h.sink.last(.capture)
                == .capture(
                    CaptureSettings(
                        shareScope: .app(bundleID: "com.apple.Notes"),
                        neverLookApps: ["com.apple.Passwords", "com.example.Bank"])))
        // Adding one twice keeps one.
        h.model.addNeverLookApp("com.example.Bank", defaults: defaults)
        #expect(h.model.settings.neverLookApps?.filter { $0 == "com.example.Bank" }.count == 1)
    }

    @Test func voiceSettingsReachVoice() {
        let h = SettingsHarness()
        h.model.setReadAnswersAloud(true)
        h.model.setVoiceIdentifier("com.apple.voice.premium.en-US.Zoe")
        h.model.setSpokenLanguage("zh-Hans")
        h.model.setRecognizer(.openai)
        h.model.setFastReplies(true)
        #expect(h.saved.fastReplies)
        guard case .voice(let v) = h.sink.last(.voice) else {
            Issue.record("no voice effect")
            return
        }
        #expect(v.readAnswersAloud)
        #expect(v.voiceIdentifier == "com.apple.voice.premium.en-US.Zoe")
        #expect(v.spokenLanguage == "zh-Hans")
        #expect(v.recognizer == .openai)
        #expect(h.saved.voice == v)
    }

    @Test func modelChoicesReachTheEngineAndAreForgottenWithTheirVendor() {
        let h = SettingsHarness()
        let task = ModelChoice(vendor: "openai", model: "gpt-x")
        let judge = ModelChoice(vendor: "gemini", model: "flash")
        h.model.setTaskModel(task)
        h.model.setJudgeModel(judge)
        #expect(h.sink.last(.models) == .models(ModelSelection(task: task, judge: judge)))
        h.model.forgetModels(of: "gemini")
        #expect(h.sink.last(.models) == .models(ModelSelection(task: task, judge: nil)))
        #expect(ModelSelection(task: task, judge: nil).effectiveJudge == task)
        // Single-model mode: no judge, whatever is chosen.
        h.model.setJudgeModel(judge)
        h.model.setSingleModel(true)
        #expect(h.sink.last(.models) == .models(ModelSelection(task: task, judge: judge, single: true)))
        #expect(ModelSelection(task: task, judge: judge, single: true).effectiveJudge == nil)
        #expect(AppSettings().singleModel == false)
    }

    @Test func aRefreshAppliesChangesMadeElsewhere() {
        let h = SettingsHarness()
        h.store.update { $0.appearance = .light }
        h.sink.applied.removeAll()
        h.model.refresh()
        #expect(h.model.settings.appearance == .light)
        #expect(h.sink.applied == [.appearance(.light)])
    }
}

/// The Shortcuts page: a recorded shortcut is checked before it is saved.
@MainActor @Suite struct ShortcutSettingsTests {
    static let cmdShiftK = Shortcut("shift+cmd+k")!
    static let ctrlSpace = Shortcut.defaultTalk

    @Test func aFreeShortcutIsSavedAndRegistered() {
        let h = SettingsHarness()
        #expect(h.model.record(Self.cmdShiftK, for: .stop) == nil)
        #expect(h.model.settings.shortcuts.stop == Self.cmdShiftK)
        guard case .shortcuts(let s) = h.sink.last(.shortcuts) else {
            Issue.record("no shortcut effect")
            return
        }
        #expect(s.stop == Self.cmdShiftK)
        #expect(h.saved.shortcuts.stop == Self.cmdShiftK)
    }

    @Test func aConflictIsRefusedWithItsReasonAndNothingIsSaved() throws {
        let h = SettingsHarness()
        let before = h.model.settings.shortcuts
        h.sink.applied.removeAll()

        // Spotlight's shortcut.
        let spotlight = try #require(h.model.record(Shortcut("cmd+space")!, for: .openBox))
        #expect(spotlight.blocking)
        #expect(spotlight.l10nKey == "settings.shortcuts.conflict.system.spotlight")
        #expect(h.model.shortcutConflicts[.openBox] == spotlight)

        // Another of this app's shortcuts.
        let own = try #require(h.model.record(Shortcut.defaultOpenBox, for: .stop))
        #expect(own.reason == .usedByThisApp(.openBox))

        // Esc and plain keys.
        #expect(h.model.record(Shortcut(keyCode: Shortcut.escapeKeyCode, modifiers: [.cmd]), for: .stop)?.reason == .escapeIsReserved)
        #expect(h.model.record(Shortcut("k")!, for: .stop)?.reason == .needsModifier)

        #expect(h.model.settings.shortcuts == before)
        #expect(h.sink.applied.isEmpty, "a refused shortcut is never registered")
        #expect(h.saved.shortcuts == before)
    }

    @Test func talkShowsThisMacsDefaultUntilChosen() {
        let plain = SettingsHarness()
        #expect(plain.model.shortcut(for: .talk) == Self.ctrlSpace)

        // Two input sources: macOS switches them with ⌃Space.
        let chinese = SettingsHarness(system: { $0.state = SystemShortcutState(symbolicHotKeys: nil, keyboardSources: 2) })
        #expect(chinese.model.shortcut(for: .talk) == SystemShortcuts.fallbackTalk)
        // Choosing ⌃Space there anyway is the user's call: saved with a warning.
        let warning = chinese.model.record(Self.ctrlSpace, for: .talk)
        #expect(warning?.blocking == false)
        #expect(chinese.model.settings.shortcuts.talk == Self.ctrlSpace)
    }

    @Test func restoreDefaultsBringsBackTheShortcutsOfANewInstall() {
        let h = SettingsHarness()
        h.model.record(Self.cmdShiftK, for: .openBox)
        h.model.record(Shortcut("shift+cmd+j")!, for: .stop)
        _ = h.model.record(Shortcut("cmd+space")!, for: .talk)
        h.model.restoreDefaultShortcuts()
        #expect(h.model.settings.shortcuts == ShortcutSettings())
        #expect(h.model.shortcutConflicts.isEmpty)
        #expect(h.sink.last(.shortcuts) == .shortcuts(ShortcutSettings()))
    }

    @Test func clearingAShortcutUnregistersIt() {
        let h = SettingsHarness()
        h.model.record(Self.cmdShiftK, for: .stop)
        h.model.clearShortcut(.stop)
        #expect(h.model.settings.shortcuts.stop == nil)
        #expect(h.sink.last(.shortcuts) == .shortcuts(ShortcutSettings()))
    }

    @Test func registrationProblemsAreShown() {
        let h = SettingsHarness()
        h.sink.shortcutNotices = [.taken(.stop, Self.cmdShiftK)]
        h.model.record(Self.cmdShiftK, for: .stop)
        #expect(h.model.shortcutNotices == [.taken(.stop, Self.cmdShiftK)])
    }
}

@Suite struct WindowPresenceTests {
    @Test func theAppIsRegularOnlyWhileAWindowIsOpen() {
        var p = WindowPresence()
        #expect(p.policy == .accessory)
        #expect(p.opened("settings") == .regular)
        #expect(p.opened("history") == nil)
        #expect(p.closed("settings") == nil, "history is still open")
        #expect(p.closed("history") == .accessory)
        #expect(p.closed("history") == nil)
    }
}

@Suite struct SettingsPagesTests {
    @Test func everyPageWithWorkingSettingsIsShownInSidebarOrder() {
        #expect(SettingsPage.shown == [.general, .models, .voice, .safety, .shortcuts, .appNotes, .about])
    }

    @Test func islandScreenIsStoredAndReadBack() {
        var s = AppSettings()
        s.islandScreen = .main
        #expect(AppSettings(object: s.storedObject).islandScreen == .main)
        #expect(AppSettings(object: ["islandScreen": .string("moon")]).islandScreen == .pointer)
    }
}
