import AgentHost
import AppCore
import AppKit
import MacBridge
import Providers

/// Starts the app as an accessory: no Dock icon, the menu bar entry and the
/// floating island. Windows such as Settings and History switch the policy
/// to `.regular` while open and back to `.accessory` when the last one closes.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusMenu: StatusMenu?
    private var island: IslandController?
    private var onboarding: OnboardingWindowController?
    /// One registrar for every global shortcut of the app; each user gets
    /// its own channel (Carbon hands each hot key to a single handler).
    private let hotKeys = HotKeyHub(base: CarbonHotKeys())
    let model = AppModel(l10n: .shared)
    private let store = SettingsStore()
    /// Memory, app notes and common words, in the private data folder.
    private let personal = PersonalData(directory: .standard())
    lazy var onboardingProgress = OnboardingProgressStore(backend: UserDefaultsSettingsBackend())
    /// Where every settings change goes (window effects, shortcuts, reading
    /// aloud, never-look apps, the settings a task reads).
    let effects = SettingsEffectRouter()
    private(set) var settings: SettingsModel?
    private var settingsWindow: SettingsWindowController?
    private var neverLook: NeverLookGuard?
    /// The agent: instant commands, the task loop, the Mac side.
    private(set) var launcher: AgentLauncher?
    private var voice: VoiceInput?
    /// Live conversations.
    private var live: LiveController?
    /// Finished tasks, their window and "Run again".
    private var history: HistoryFeature?
    /// The drawing overlay for what tasks and other AI tools point out.
    private var drawing: DrawRelay?
    /// Other AI tools (the MCP service) and Antigravity.
    private(set) var tools: AgentTools?
    private var modelNameWatch: Task<Void, Never>?
    /// Checking for and installing updates.
    private var updates: UpdateController?

    /// Remembers that moving the talk shortcut was announced once.
    static let talkMovedKey = "shortcuts.talkMoved"

    func applicationDidFinishLaunching(_ notification: Notification) {
        // `--diagnose-live-audio`: open the microphone and speaker as a live
        // conversation does for two seconds, keep what happened (numbers
        // only) in the app's defaults, and quit.
        if CommandLine.arguments.contains("--diagnose-live-audio") {
            DispatchQueue.global().async {
                LiveAudioDiagnosis.runAndRemember()
                exit(0)
            }
            return
        }
        NSApp.setActivationPolicy(.accessory)
        let firstRun = FirstRunDryRun(progress: onboardingProgress)
        model.adjustMode = { firstRun.mode(for: $0) }
        let island = IslandController(model: model, hotKeys: hotKeys.channel())
        island.start()
        self.island = island
        let statusMenu = StatusMenu(
            l10n: .shared, model: model, openTextBox: { [weak island] in island?.takeKeyboard() },
            openHistory: { [weak self] in self?.history?.show() },
            openSettings: { [weak self] in self?.showSettings() })
        self.statusMenu = statusMenu
        startSettings(island: island, statusMenu: statusMenu)
        startAgent()
        if case .show(let step) = OnboardingLaunch.decide(settings: store.current, progress: onboardingProgress.current) {
            showOnboarding(at: step)
        }
    }

    /// Opens first-run onboarding at `step` (where it stopped last time).
    func showOnboarding(at step: OnboardingStep) {
        guard onboarding == nil else { return }
        let onboardingModel = OnboardingModel(
            settings: store, store: onboardingProgress,
            connector: LiveOnboardingConnector(settings: store, l10n: .shared), access: SystemPermissions(),
            listApps: { runningShareableApps() })
        onboardingModel.onReopen = { reopenApp() }
        let controller = OnboardingWindowController(model: onboardingModel, l10n: .shared)
        controller.onFinish = { [weak self] ending in
            self?.onboarding = nil
            // Onboarding saved its choices straight to the store; apply them.
            self?.settings?.refresh()
            // An example sentence runs at once; the first task is a dry run.
            if case .tryExample(let text) = ending { self?.model.start(text, mode: .dryRun) }
        }
        onboarding = controller
        controller.show(at: step)
    }

    /// Applies the saved settings and keeps applying every change.
    private func startSettings(island: IslandController, statusMenu: StatusMenu) {
        let l10n = L10n.shared
        // The interface language is the language preference's; the settings follow it.
        if store.current.language != l10n.language {
            store.update { $0.language = l10n.language }
        }
        let readAloud = ReadAloud(output: SystemSpeechOutput())
        let history = HistoryFeature(settings: store, model: model, l10n: l10n)
        self.history = history
        let sounds = PromptSounds()
        sounds.apply(store.current.voice)
        let drawing = DrawRelay()
        self.drawing = drawing
        model.onEvent = { event in
            readAloud.handle(event)
            history.handle(event)
            drawing.handle(event)
            if let cue = PromptSounds.cue(for: event) { sounds.play(cue) }
        }
        effects.readAloud = readAloud
        effects.promptSounds = sounds
        let guardian = NeverLookGuard(list: NeverLookList.defaults())
        guardian.start()
        neverLook = guardian
        effects.neverLook = guardian
        effects.shortcuts = ShortcutBinder(registrar: hotKeys.channel(), clock: SystemSessionClock(), monitor: nil) {
            [weak self] event in self?.shortcut(event)
        }
        effects.systemShortcuts = { SystemShortcutReader.current() }
        let defaults = UserDefaults.standard
        effects.talkMovedBefore = { defaults.bool(forKey: Self.talkMovedKey) }
        effects.markTalkMoved = { defaults.set(true, forKey: Self.talkMovedKey) }
        effects.onTalkMoved = { [weak self] moved in
            // Saved after the current change has been applied.
            Task { @MainActor in self?.settings?.update { $0.shortcuts.talk = moved } }
        }
        effects.onLanguage = { l10n.setLanguage($0) }
        effects.onAppearance = { appearance in
            switch appearance {
            case .system: NSApp.appearance = nil
            case .light: NSApp.appearance = NSAppearance(named: .aqua)
            case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
            }
        }
        effects.onMenuBarIcon = { [weak statusMenu] in statusMenu?.setVisible($0) }
        effects.onIslandScreen = { [weak island] in island?.alwaysMainScreen = $0 == .main }
        effects.onDefaultMode = { [weak self] mode in
            guard let self, !self.model.taskRunning else { return }
            self.model.draftMode = mode
        }
        let settings = SettingsModel(store: store, reactor: SettingsReactor(sink: effects), system: MacSettingsSystem())
        self.settings = settings
        let updates = UpdateController(settings: settings)
        updates.isBusy = { [model] in model.taskRunning || model.liveActive }
        updates.start()
        self.updates = updates
        statusMenu.update = (
            version: { [weak updates] in updates?.offeredVersion },
            open: { [weak self] in
                self?.settings?.page = .about
                self?.showSettings()
            })
        settingsWindow = SettingsWindowController { [store, personal, weak self] in
            SettingsServices.live(
                l10n: l10n, settings: settings, store: store, personal: personal, tools: self?.tools,
                updates: self?.updates, eraseAll: { self?.eraseAllLocalData() ?? false })
        }
    }

    /// Connects the island to the agent and voice input.
    private func startAgent() {
        guard let neverLook else { return }
        let launcher = AgentLauncher(
            model: model, effects: effects, settings: store, personal: personal, neverLook: neverLook, l10n: .shared)
        launcher.onSetupProblem = { [weak self] _ in
            // Choose a model, agree to send to it, or sign in again: Settings, Models.
            self?.model.markSetupMissing()
            self?.showSettings()
        }
        launcher.islandFrame = { [weak self] in self?.island?.panel.frame }
        let routines = history?.routines
        launcher.routine = { routines?.match($0) }
        if let settings {
            let effects = effects
            let tools = AgentTools(
                session: launcher.session, wiring: launcher.wiring, model: model, store: store, settings: settings, l10n: .shared,
                scope: { await MainActor.run { AgentLauncher.scope(effects.engine.capture.shareScope) } })
            tools.onAgyProblem = { [weak self] in
                self?.settings?.page = .models
                self?.showSettings()
            }
            launcher.tools = tools
            self.tools = tools
            effects.onOtherAITools = { on in Task { await tools.otherTools.apply(enabled: on) } }
            Task { await tools.otherTools.apply(enabled: store.current.otherAIToolsEnabled) }
        }
        watchModelName()
        model.launcher = launcher
        if let drawing {
            // Background clicks show the indicator pointer; Esc clears drawings.
            launcher.showClicks(on: drawing)
            launcher.onEscape = { [weak drawing] in drawing?.clearByUser() }
        }
        model.onPrepare = { [weak launcher] in launcher?.prepare() }
        model.onRelax = { [weak launcher, weak drawing = self.drawing] in
            drawing?.clear()
            launcher?.relax()
        }
        self.launcher = launcher
        let words = personal.commonWords
        let voice = VoiceInput(
            model: model, launcher: launcher, readAloud: effects.readAloud, neverLook: neverLook,
            sounds: effects.promptSounds, commonWords: { words.words })
        voice.settings = store.current.voice
        let speechConsents = ConsentStore(settings: store)
        let openAI = (try? VendorCatalog.bundled())?[OpenAITranscription.vendorID]
        voice.cloudTranscriber = {
            guard let openAI, let cloud = OpenAITranscription.ready(vendor: openAI, consents: speechConsents) else { return nil }
            return { wav, hints in try await cloud.transcribe(wav: wav, hints: hints) }
        }
        voice.interfaceLanguage = { [store] in store.current.language.rawValue }
        effects.onVoiceInput = { [weak voice] in voice?.settings = $0 }
        model.onTalk = { [weak voice, weak model] in
            guard let voice else { return }
            // Started from the button: it ends with Done or the talk key.
            if !voice.active { model?.listeningUntilPressed = true }
            voice.toggle()
        }
        model.onCancelTalk = { [weak voice] in voice?.cancel() }
        voice.onEnded = { [weak self, weak model] in
            model?.listeningUntilPressed = false
            self?.effects.shortcuts?.resetTalk()
        }
        self.voice = voice
        let live = LiveController(model: model, launcher: launcher, store: store, l10n: .shared)
        live.onSetupProblem = { [weak self] in
            self?.settings?.page = .models
            self?.showSettings()
        }
        live.voiceBusy = { [weak voice] in voice?.active ?? false }
        model.live = live
        self.live = live
    }

    /// The model the text box row names, as the settings change.
    private func watchModelName() {
        let catalog = try? VendorCatalog.bundled()
        model.vendorName = { id in
            if id == ChatGPTEndpoints.apiVendorID { return "ChatGPT" }
            return catalog?[id]?.names.name(for: L10n.shared.language) ?? id
        }
        let changes = store.changes()
        let l10n = L10n.shared
        modelNameWatch = Task { [weak self] in
            for await s in changes {
                self?.model.modelName = s.taskModel.map { choice in
                    if AgyPlan.isChosen(choice) { return l10n("island.agy.name") }
                    if choice.vendor == ChatGPTEndpoints.apiVendorID { return choice.model }
                    let vendor = catalog?[choice.vendor]?.names.name(for: l10n.language) ?? choice.vendor
                    return l10n("settings.models.option", vendor, choice.model)
                }
            }
        }
    }

    /// "Delete all local data" in About: the data folder, the logs and the
    /// settings go; what is loaded now is emptied too. Keys and sign-ins
    /// stay in the keychain until removed on the Models page.
    func eraseAllLocalData() -> Bool {
        launcher?.stop()
        let erased = (try? LocalDataEraser.eraseAll(
            data: .standard(), logs: Brand.logDirectory(), settings: store)) != nil
        history?.reload()
        personal.reload()
        settings?.refresh()
        return erased
    }

    private func shortcut(_ event: ShortcutBinder.Event) {
        switch event {
        case .talk(.start):
            // The live conversation has the microphone; speech recognition
            // never runs beside it.
            guard !model.liveActive else { return }
            if let voice { voice.keyDown() } else { island?.takeKeyboard() }
        case .talk(.finish):
            voice?.keyUp()
        case .talk(.keepListening):
            if voice?.active == true { model.listeningUntilPressed = true }
        case .live:
            model.toggleLive()
        case .openBox:
            island?.takeKeyboard()
        case .stop:
            model.stop()
        }
    }

    func showSettings() {
        settingsWindow?.show()
    }

    /// Opening the app again (Finder, Dock, Spotlight) shows Settings: the
    /// way back when the menu bar entry is hidden.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        updates?.stop()
        live?.shutdown()
        launcher?.shutdown()
        island?.stop()
        effects.shortcuts?.unregisterAll()
        neverLook?.stop()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
