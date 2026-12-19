import AppCore
import Foundation
import LegacyCapture
import Synchronization
import TestSupport
import Testing

@testable import MacBridge

@MainActor
final class StaticSystem: SettingsSystem {
    var opensAtLogin = false
    var state = SystemShortcutState(symbolicHotKeys: nil, keyboardSources: 1)
    func setOpensAtLogin(_ on: Bool) -> Bool {
        opensAtLogin = on
        return on
    }
    func shortcutState() -> SystemShortcutState { state }
}

/// The settings switches reach the real parts that use them: reading
/// aloud, the global shortcuts, the never-look apps and the engine's
/// settings. Everything runs with fakes underneath (no sound, no global
/// shortcut, no real app list).
@MainActor @Suite struct SettingsEffectRouterTests {
    @MainActor struct Rig {
        let store = SettingsStore(backend: MemorySettingsBackend())
        let output = RecordingSpeechOutput()
        let reader: ReadAloud
        let keys = FakeHotKeys()
        let registry = ExcludedProcesses()
        let guardian: NeverLookGuard
        let router = SettingsEffectRouter()
        let system = StaticSystem()
        let model: SettingsModel
        let window = WindowLog()

        @MainActor final class WindowLog {
            var appearance: [Appearance] = []
            var menuBar: [Bool] = []
            var island: [IslandScreen] = []
            var mode: [RunMode] = []
            var language: [AppLanguage] = []
            var savedTalk: [Shortcut?] = []
            var otherTools: [Bool] = []
        }

        init(running: [NeverLookGuard.RunningApp] = []) {
            reader = ReadAloud(output: output, fallbackLanguage: { "en" }, region: "US")
            guardian = NeverLookGuard(
                list: NeverLookList(bundleIDs: []), registry: registry, running: { running }, lookup: { _ in nil },
                notifications: NotificationCenter())
            router.readAloud = reader
            router.shortcuts = ShortcutBinder(registrar: keys, clock: ManualClock(), monitor: nil) { _ in }
            router.neverLook = guardian
            router.defaultNeverLook = { NeverLookList(bundleIDs: ["com.apple.Passwords"]) }
            let log = window
            router.onAppearance = { log.appearance.append($0) }
            router.onMenuBarIcon = { log.menuBar.append($0) }
            router.onIslandScreen = { log.island.append($0) }
            router.onDefaultMode = { log.mode.append($0) }
            router.onLanguage = { log.language.append($0) }
            router.onTalkMoved = { log.savedTalk.append($0) }
            router.onOtherAITools = { log.otherTools.append($0) }
            let system = self.system
            router.systemShortcuts = { system.state }
            model = SettingsModel(store: store, reactor: SettingsReactor(sink: router), system: system)
        }
    }

    @Test func speakRepliesTurnsReadingOnAndOffAtOnce() {
        let rig = Rig()
        #expect(!rig.reader.isEnabled)
        rig.model.setReadAnswersAloud(true)
        #expect(rig.reader.isEnabled)
        rig.reader.handle(.say("Opening Safari"))
        #expect(rig.output.texts == ["Opening Safari"])
        #expect(rig.output.isRunning)

        // Off while it speaks: it stops mid-sentence.
        rig.model.setReadAnswersAloud(false)
        #expect(!rig.reader.isEnabled)
        #expect(rig.output.stops == 1)
        rig.reader.handle(.say("Done"))
        #expect(rig.output.texts == ["Opening Safari"])
    }

    @Test func theChosenVoiceIsUsed() {
        let rig = Rig()
        rig.model.setReadAnswersAloud(true)
        rig.model.setVoiceIdentifier(TestVoices.daniel.identifier)
        rig.reader.handle(.say("Hello there"))
        #expect(rig.output.spoken.first?.voiceIdentifier == TestVoices.daniel.identifier)
    }

    @Test func shortcutsAreRegisteredAsRecorded() throws {
        let rig = Rig()
        // The defaults are registered at start.
        #expect(Set(rig.keys.registered.values) == [Shortcut.defaultTalk, Shortcut.defaultOpenBox])

        let stop = try #require(Shortcut("shift+cmd+period"))
        rig.model.record(stop, for: .stop)
        #expect(Set(rig.keys.registered.values) == [Shortcut.defaultTalk, Shortcut.defaultOpenBox, stop])
        #expect(rig.router.activeShortcuts[.stop] == stop)

        let open = try #require(Shortcut("shift+cmd+k"))
        rig.model.record(open, for: .openBox)
        #expect(rig.router.activeShortcuts[.openBox] == open)
        #expect(!rig.keys.registered.values.contains(Shortcut.defaultOpenBox), "the old one is let go")

        // A refused shortcut never reaches the registrar.
        let attempts = rig.keys.attempts.count
        rig.model.record(Shortcut("cmd+q")!, for: .stop)
        #expect(rig.keys.attempts.count == attempts)

        rig.model.clearShortcut(.stop)
        #expect(rig.router.activeShortcuts[.stop] == nil)
        rig.model.restoreDefaultShortcuts()
        #expect(Set(rig.keys.registered.values) == [Shortcut.defaultTalk, Shortcut.defaultOpenBox])
    }

    @Test func aShortcutAnotherAppHoldsIsReported() throws {
        let rig = Rig()
        let stop = try #require(Shortcut("shift+cmd+period"))
        rig.keys.taken = [stop]
        rig.model.record(stop, for: .stop)
        #expect(rig.model.shortcutNotices == [.taken(.stop, stop)])
    }

    @Test func neverLookAppsAreKeptOutOfCaptureAtOnce() {
        let notes = NeverLookGuard.RunningApp(pid: 501, bundleID: "com.apple.Notes")
        let passwords = NeverLookGuard.RunningApp(pid: 502, bundleID: "com.apple.Passwords")
        let rig = Rig(running: [notes, passwords])
        // Never edited: the default list applies.
        #expect(rig.registry.current == [502])

        rig.model.addNeverLookApp("com.apple.Notes", defaults: ["com.apple.Passwords"])
        #expect(rig.registry.current == [501, 502])
        #expect(rig.guardian.refuses(bundleID: "com.apple.Notes"))

        rig.model.removeNeverLookApp("com.apple.Passwords", defaults: ["com.apple.Passwords"])
        #expect(rig.registry.current == [501])
    }

    @Test func engineSettingsFollowTheSafetyPage() {
        let rig = Rig()
        #expect(rig.router.engine.safety.askMeFirst)
        rig.model.confirmAskMeFirstOff()
        rig.model.setConfirmWait(15)
        #expect(rig.router.engine.safety == SafetySettings(askMeFirst: false, judgeDecides: true, judgeTimeout: 5, confirmTimeout: 15))
        rig.model.setAllowTakeover(true)
        rig.model.setTakeoverSensitivity(.high)
        #expect(rig.router.engine.takeover == TakeoverPermission(allowed: true, tolerance: .sensitive))
        rig.model.setShareScope(.app(bundleID: "com.apple.Safari"))
        #expect(rig.router.engine.capture.shareScope == .app(bundleID: "com.apple.Safari"))
        rig.model.setTaskModel(ModelChoice(vendor: "gemini", model: "flash"))
        #expect(rig.router.engine.models.task == ModelChoice(vendor: "gemini", model: "flash"))
    }

    @Test func windowEffectsReachTheirClosures() {
        let rig = Rig()
        rig.model.setAppearance(.dark)
        rig.model.setShowMenuBarIcon(false)
        rig.model.setIslandScreen(.main)
        rig.model.setAllowTakeover(true)
        rig.model.setDefaultMode(.takeover)
        rig.model.setLanguage(.simplifiedChinese)
        #expect(rig.window.appearance == [.system, .dark])
        #expect(rig.window.menuBar == [true, false])
        #expect(rig.window.island == [.pointer, .main])
        #expect(rig.window.mode == [.background, .takeover])
        #expect(rig.window.language == [.english, .simplifiedChinese])
    }

    @Test func otherAIToolsReachTheServiceOnlyAfterTheNotice() {
        let rig = Rig()
        #expect(rig.window.otherTools == [false], "off at start")
        _ = rig.model.setOtherAIToolsEnabled(true)
        #expect(rig.window.otherTools == [false], "the notice comes first")
        rig.model.confirmOtherAIToolsOn()
        _ = rig.model.setOtherAIToolsEnabled(false)
        #expect(rig.window.otherTools == [false, true, false])
    }
}
