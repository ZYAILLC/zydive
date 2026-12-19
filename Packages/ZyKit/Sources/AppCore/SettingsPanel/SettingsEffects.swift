import Foundation

/// Takeover as the user allows it: whether tasks may take the real mouse and
/// keyboard at all, and how little user motion stops them.
public struct TakeoverPermission: Hashable, Sendable {
    public var allowed: Bool
    /// The pointer tolerance of takeover detection (`InputArbiter`).
    public var tolerance: PointerTolerance

    public init(allowed: Bool, tolerance: PointerTolerance) {
        self.allowed = allowed
        self.tolerance = tolerance
    }
}

/// What the model may see: the shared area and the apps it never sees
/// (nil: the installed password managers).
public struct CaptureSettings: Hashable, Sendable {
    public var shareScope: ShareScopeSetting
    public var neverLookApps: [String]?

    public init(shareScope: ShareScopeSetting, neverLookApps: [String]?) {
        self.shareScope = shareScope
        self.neverLookApps = neverLookApps
    }
}

/// The models tasks use.
public struct ModelSelection: Hashable, Sendable {
    public var task: ModelChoice?
    /// nil: the same as `task`.
    public var judge: ModelChoice?
    /// Single-model mode: no judge is used, whatever `judge` says.
    public var single: Bool

    public init(task: ModelChoice?, judge: ModelChoice?, single: Bool = false) {
        self.task = task
        self.judge = judge
        self.single = single
    }

    /// The judge actually used: none in single-model mode, else the
    /// chosen one, else the task model.
    public var effectiveJudge: ModelChoice? { single ? nil : judge ?? task }
}

/// One part of the settings as the rest of the app consumes it. Every
/// setting the settings window shows ends up in exactly one of these.
public enum SettingsEffect: Hashable, Sendable {
    case language(AppLanguage)
    case appearance(Appearance)
    case menuBarIcon(visible: Bool)
    case islandScreen(IslandScreen)
    /// The mode the island's text box starts new tasks in.
    case defaultMode(RunMode)
    /// What the safety gate reads ("Ask me first", the wait for an answer).
    case safety(SafetySettings)
    case takeover(TakeoverPermission)
    case capture(CaptureSettings)
    /// Reading answers aloud, the voice, the spoken language and microphone.
    case voice(VoiceSettings)
    case shortcuts(ShortcutSettings)
    case models(ModelSelection)
    /// Whether other AI tools may connect (the MCP service listens).
    case otherAITools(enabled: Bool)

    /// A name for the kind of effect, to tell which ones changed.
    public var group: Group {
        switch self {
        case .language: .language
        case .appearance: .appearance
        case .menuBarIcon: .menuBarIcon
        case .islandScreen: .islandScreen
        case .defaultMode: .defaultMode
        case .safety: .safety
        case .takeover: .takeover
        case .capture: .capture
        case .voice: .voice
        case .shortcuts: .shortcuts
        case .models: .models
        case .otherAITools: .otherAITools
        }
    }

    public enum Group: String, Hashable, Sendable, CaseIterable {
        case language, appearance, menuBarIcon, islandScreen, defaultMode, safety, takeover, capture, voice, shortcuts,
            models, otherAITools
    }
}

extension AppSettings {
    /// The safety gate's view of these settings.
    public var safetySettings: SafetySettings {
        // With the judge deciding, a late answer costs a question to the
        // user, so it gets longer to answer.
        SafetySettings(
            askMeFirst: askMeFirst, judgeDecides: judgeDecides, judgeTimeout: judgeDecides ? 5 : 2.5,
            confirmTimeout: Double(confirmWaitSeconds))
    }

    /// Takeover detection's tolerance for the chosen sensitivity: high
    /// stops on the smallest motion, low suits assistive pointing devices.
    public var pointerTolerance: PointerTolerance {
        switch takeoverSensitivity {
        case .high: .sensitive
        case .normal: .standard
        case .low: .assistive
        }
    }

    /// The mode a new task starts in. Take over only while it is allowed;
    /// a mode that is not offered now starts as a dry run (it fails safe:
    /// nothing acts until the user picks a mode that does).
    public var effectiveDefaultMode: RunMode {
        defaultMode == .takeover && !allowTakeover ? .background : defaultMode.offeredOrDryRun
    }

    /// Every effect of these settings, in a fixed order.
    public var effects: [SettingsEffect] {
        [
            .language(language),
            .appearance(appearance),
            .menuBarIcon(visible: showMenuBarIcon),
            .islandScreen(islandScreen),
            .defaultMode(effectiveDefaultMode),
            .safety(safetySettings),
            .takeover(TakeoverPermission(allowed: allowTakeover, tolerance: pointerTolerance)),
            .capture(CaptureSettings(shareScope: shareScope, neverLookApps: neverLookApps)),
            .voice(voice),
            .shortcuts(shortcuts),
            .models(ModelSelection(task: taskModel, judge: judgeModel, single: singleModel)),
            .otherAITools(enabled: otherAIToolsEnabled),
        ]
    }
}

/// Where the effects go: the app hands each one to the part that uses it
/// (the island, the menu bar entry, the hot keys, reading aloud, the
/// capture filters, the engine's settings).
@MainActor
public protocol SettingsEffectSink: AnyObject {
    /// Applies one effect. Registering shortcuts returns what to tell the
    /// user (a shortcut another app holds); every other effect returns none.
    func apply(_ effect: SettingsEffect) -> [ShortcutNotice]
}

/// Hands the settings to the sink: everything the first time, then only
/// the effects whose value changed. Changes made anywhere (the settings
/// window, onboarding, the island) go through here, so a setting always
/// takes effect the moment it is saved.
@MainActor
public final class SettingsReactor {
    public let sink: any SettingsEffectSink
    private var applied: [SettingsEffect.Group: SettingsEffect] = [:]
    /// What the last shortcut registration reported.
    public private(set) var shortcutNotices: [ShortcutNotice] = []

    public init(sink: any SettingsEffectSink) {
        self.sink = sink
    }

    /// Applies what changed since the last call. Returns the effects applied.
    @discardableResult
    public func apply(_ settings: AppSettings) -> [SettingsEffect] {
        var done: [SettingsEffect] = []
        for effect in settings.effects where applied[effect.group] != effect {
            applied[effect.group] = effect
            let notices = sink.apply(effect)
            if effect.group == .shortcuts { shortcutNotices = notices }
            done.append(effect)
        }
        return done
    }

    /// Forgets what was applied, so the next `apply` applies everything
    /// (after the parts that consume the effects were rebuilt).
    public func reset() {
        applied = [:]
    }
}
