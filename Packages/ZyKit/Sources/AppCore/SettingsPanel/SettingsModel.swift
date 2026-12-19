import Foundation

/// The pages of the settings window, in sidebar order.
public enum SettingsPage: String, Hashable, Sendable, CaseIterable {
    case general, models, voice, safety, shortcuts, appNotes, about

    /// The pages shown now; a page whose settings do nothing yet is not shown.
    public static let shown: [SettingsPage] = [.general, .models, .voice, .safety, .shortcuts, .appNotes, .about]
}

/// What the settings ask of the system: the login item and the system's
/// own shortcuts. The app uses `SMAppService` and the macOS preferences;
/// tests use a fake.
@MainActor
public protocol SettingsSystem: AnyObject {
    /// Whether the app opens at login.
    var opensAtLogin: Bool { get }
    /// Turns opening at login on or off and returns the state afterwards
    /// (unchanged when macOS refused).
    func setOpensAtLogin(_ on: Bool) -> Bool
    /// The macOS shortcuts that matter for this app's shortcuts.
    func shortcutState() -> SystemShortcutState
}

/// The settings window's model: every control reads from `settings` and
/// changes through one of the methods here. A change is saved at once (no
/// save button) and handed to the rest of the app through the reactor, so
/// it takes effect at once too.
///
/// The rules that are not just "store the value" live here, where they are
/// tested: take over must be allowed before it can be the default mode;
/// turning "Ask me first" off needs a second confirmation after its
/// notice; a shortcut that conflicts is refused and the reason kept for the
/// row; the wait for an answer is one of 15, 30 or 60 seconds.
@MainActor @Observable
public final class SettingsModel {
    public private(set) var settings: AppSettings
    public private(set) var opensAtLogin: Bool
    /// The last attempt to change the login item did not take.
    public private(set) var loginItemFailed = false
    /// Why the last shortcut recorded for an action was refused, or the
    /// warning for the one that was kept.
    public private(set) var shortcutConflicts: [ShortcutAction: ShortcutConflict] = [:]
    /// What registering the shortcuts reported (another app holds one ...).
    public private(set) var shortcutNotices: [ShortcutNotice] = []
    /// The page on show.
    public var page: SettingsPage = .general

    @ObservationIgnored public let store: SettingsStore
    @ObservationIgnored public let reactor: SettingsReactor
    @ObservationIgnored public let system: any SettingsSystem

    public init(store: SettingsStore, reactor: SettingsReactor, system: any SettingsSystem) {
        self.store = store
        self.reactor = reactor
        self.system = system
        settings = store.current
        opensAtLogin = system.opensAtLogin
        reactor.apply(settings)
        shortcutNotices = reactor.shortcutNotices
    }

    /// Reads the settings again (after a change made elsewhere, such as
    /// onboarding) and applies what changed.
    public func refresh() {
        settings = store.current
        opensAtLogin = system.opensAtLogin
        reactor.apply(settings)
        shortcutNotices = reactor.shortcutNotices
    }

    /// Saves a change and applies it.
    public func update(_ change: (inout AppSettings) -> Void) {
        settings = store.update(change)
        reactor.apply(settings)
        shortcutNotices = reactor.shortcutNotices
    }

    // MARK: - General

    public func setLanguage(_ language: AppLanguage) { update { $0.language = language } }

    public func setAppearance(_ appearance: Appearance) { update { $0.appearance = appearance } }

    public func setIslandScreen(_ screen: IslandScreen) { update { $0.islandScreen = screen } }

    public func setShowMenuBarIcon(_ on: Bool) { update { $0.showMenuBarIcon = on } }

    /// Not a stored setting: the login item is the system's.
    public func setOpensAtLogin(_ on: Bool) {
        let now = system.setOpensAtLogin(on)
        opensAtLogin = now
        loginItemFailed = now != on
    }

    /// How long finished tasks stay in History. "Off" also empties it.
    public func setHistoryRetention(_ retention: HistoryRetention) { update { $0.historyRetention = retention } }

    public func setMemoryEnabled(_ on: Bool) { update { $0.memoryEnabled = on } }

    /// Saved cut to `AppSettings.customInstructionsLimit` characters.
    public func setCustomInstructions(_ text: String) {
        update { $0.customInstructions = CustomInstructions.clamp(text) }
    }

    // MARK: - Safety and privacy

    /// Take over can be the default only while it is allowed. Returns
    /// false when the mode was refused.
    @discardableResult
    public func setDefaultMode(_ mode: RunMode) -> Bool {
        guard mode.isOffered, mode != .takeover || settings.allowTakeover else { return false }
        update { $0.defaultMode = mode }
        return true
    }

    /// Turning take over off also moves a take-over default back to background.
    public func setAllowTakeover(_ on: Bool) {
        update {
            $0.allowTakeover = on
            if !on, $0.defaultMode == .takeover { $0.defaultMode = .background }
        }
    }

    public func setTakeoverSensitivity(_ s: TakeoverSensitivity) { update { $0.takeoverSensitivity = s } }

    public enum AskMeFirstAnswer: Equatable, Sendable {
        case applied
        /// Show these lines first; call `confirmAskMeFirstOff()` only on the
        /// user's own "Turn off".
        case needsConfirmation([LocalizedText])
    }

    /// Turning it on applies at once; turning it off first shows what will
    /// run without asking and what still asks.
    public func setAskMeFirst(_ on: Bool) -> AskMeFirstAnswer {
        if on || !settings.askMeFirst {
            update { $0.askMeFirst = on }
            return .applied
        }
        return .needsConfirmation(AskMeFirst.offNotice)
    }

    public func confirmAskMeFirstOff() { update { $0.askMeFirst = false } }

    public func setJudgeDecides(_ on: Bool) { update { $0.judgeDecides = on } }

    /// Turning other AI tools off applies at once (connected tools are cut
    /// off); turning them on first shows what they can do and where what
    /// they see goes.
    public func setOtherAIToolsEnabled(_ on: Bool) -> AskMeFirstAnswer {
        if !on || settings.otherAIToolsEnabled {
            update { $0.otherAIToolsEnabled = on }
            return .applied
        }
        return .needsConfirmation(OtherAITools.onNotice)
    }

    /// The user's own "Turn on" after `OtherAITools.onNotice`.
    public func confirmOtherAIToolsOn() { update { $0.otherAIToolsEnabled = true } }

    public func setConfirmWait(_ seconds: Int) {
        guard AppSettings.confirmWaitChoices.contains(seconds) else { return }
        update { $0.confirmWaitSeconds = seconds }
    }

    public func setShareScope(_ scope: ShareScopeSetting) { update { $0.shareScope = scope } }

    /// The never-look list as it applies: the saved one, or `defaults`
    /// (the installed password managers) when it was never edited.
    public func neverLookApps(defaults: [String]) -> [String] {
        settings.neverLookApps ?? defaults.sorted()
    }

    public func addNeverLookApp(_ bundleID: String, defaults: [String]) {
        let id = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return }
        var list = neverLookApps(defaults: defaults)
        guard !list.contains(id) else { return }
        list.append(id)
        update { $0.neverLookApps = list }
    }

    public func removeNeverLookApp(_ bundleID: String, defaults: [String]) {
        let list = neverLookApps(defaults: defaults).filter { $0 != bundleID }
        update { $0.neverLookApps = list }
    }

    // MARK: - Voice

    public func setReadAnswersAloud(_ on: Bool) { update { $0.voice.readAnswersAloud = on } }

    public func setVoiceIdentifier(_ id: String?) { update { $0.voice.voiceIdentifier = id } }

    public func setSpokenLanguage(_ language: String?) { update { $0.voice.spokenLanguage = language } }

    public func setRecognizer(_ recognizer: VoiceSettings.Recognizer) { update { $0.voice.recognizer = recognizer } }

    public func setFastReplies(_ on: Bool) { update { $0.fastReplies = on } }
    public func setSingleModel(_ on: Bool) { update { $0.singleModel = on } }

    /// nil: the system's default microphone.
    public func setMicrophone(_ uid: String?) { update { $0.voice.microphoneUID = uid } }

    /// Short sounds when listening starts and when a question waits.
    public func setPromptSounds(_ on: Bool) { update { $0.voice.sounds = on } }

    // MARK: - Shortcuts

    /// The shortcut of `action` as it applies: talk never chosen shows the
    /// default for this Mac.
    public func shortcut(for action: ShortcutAction) -> Shortcut? {
        if action == .talk, settings.shortcuts.talk == nil {
            return TalkShortcutChoice.resolve(saved: nil, movedBefore: true, system: system.shortcutState()).talk
        }
        return settings.shortcuts[action]
    }

    /// Records `shortcut` for `action`. A blocking conflict (Esc, no
    /// modifier, another of this app's shortcuts, a system shortcut) is
    /// refused and nothing is saved; a warning is saved with its note.
    /// Returns the conflict, if any.
    @discardableResult
    public func record(_ shortcut: Shortcut, for action: ShortcutAction) -> ShortcutConflict? {
        var others: [ShortcutAction: Shortcut] = [:]
        for a in ShortcutAction.allCases where a != action {
            if let s = self.shortcut(for: a) { others[a] = s }
        }
        let conflict = ShortcutRules.conflict(shortcut, for: action, others: others, system: system.shortcutState())
        shortcutConflicts[action] = conflict
        if conflict?.blocking == true { return conflict }
        update { $0.shortcuts[action] = shortcut }
        return conflict
    }

    /// Removes the shortcut of `action` (talk goes back to this Mac's default).
    public func clearShortcut(_ action: ShortcutAction) {
        shortcutConflicts[action] = nil
        update { $0.shortcuts[action] = nil }
    }

    /// The shortcuts a new install has.
    public func restoreDefaultShortcuts() {
        shortcutConflicts = [:]
        update { $0.shortcuts = ShortcutSettings() }
    }

    // MARK: - Models

    public func setTaskModel(_ choice: ModelChoice?) { update { $0.taskModel = choice } }

    /// nil: the same as the task model.
    public func setJudgeModel(_ choice: ModelChoice?) { update { $0.judgeModel = choice } }

    /// nil: automatic (the first realtime vendor with a key).
    public func setLiveModel(_ choice: ModelChoice?) { update { $0.liveModel = choice } }

    /// Keeps a server at an address the user entered (after its check
    /// passed). The same address again only updates its name. False when
    /// the list is full.
    @discardableResult
    public func addCustomEndpoint(_ endpoint: CustomEndpoint) -> Bool {
        var added = false
        update { s in
            if let i = s.customEndpoints.firstIndex(where: { $0.address == endpoint.address }) {
                s.customEndpoints[i] = endpoint
                added = true
            } else if s.customEndpoints.count < AppSettings.customEndpointLimit {
                s.customEndpoints.append(endpoint)
                added = true
            }
        }
        return added
    }

    /// Forgets a server the user entered.
    public func removeCustomEndpoint(address: String) {
        update { $0.customEndpoints.removeAll { $0.address == address } }
    }

    /// Where the user's `agy` is; nil or empty looks in the usual places.
    /// Only an absolute path is kept.
    public func setAgyPath(_ path: String?) {
        let trimmed = path?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        update { $0.agyPath = trimmed.hasPrefix("/") ? trimmed : nil }
    }

    /// Forgets every model choice of `vendor` (its key was removed or its
    /// account signed out).
    public func forgetModels(of vendor: String) {
        update {
            if $0.taskModel?.vendor == vendor { $0.taskModel = nil }
            if $0.judgeModel?.vendor == vendor { $0.judgeModel = nil }
            if $0.liveModel?.vendor == vendor { $0.liveModel = nil }
        }
    }
}

/// Whether the app shows in the Dock: it runs as an accessory (menu bar
/// entry and island only) and becomes a regular app while one of its
/// windows (settings, history, onboarding) is open, so the window can be
/// found with ⌘Tab and in the Dock.
public struct WindowPresence: Sendable {
    public enum Policy: Hashable, Sendable {
        case regular, accessory
    }

    public private(set) var open: Set<String> = []

    public init() {}

    public var policy: Policy { open.isEmpty ? .accessory : .regular }

    /// A window opened; returns the policy to switch to, or nil when it stays.
    public mutating func opened(_ window: String) -> Policy? {
        let before = policy
        open.insert(window)
        return policy == before ? nil : policy
    }

    /// A window closed; returns the policy to switch to, or nil when it stays.
    public mutating func closed(_ window: String) -> Policy? {
        let before = policy
        open.remove(window)
        return policy == before ? nil : policy
    }
}
