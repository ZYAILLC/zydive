import AppCore
import Foundation

/// The settings that the task engine reads when a task starts. Kept here
/// so the newest values are at hand whatever started the task.
public struct EngineSettings: Hashable, Sendable {
    public var safety = SafetySettings()
    public var takeover = TakeoverPermission(allowed: false, tolerance: .standard)
    public var capture = CaptureSettings(shareScope: .screen, neverLookApps: nil)
    public var models = ModelSelection(task: nil, judge: nil)

    public init() {}
}

/// Hands each settings effect to the part of the app that uses it.
///
/// The parts in this module are owned here and changed directly: reading
/// aloud (`ReadAloud`), the global shortcuts (`ShortcutBinder`), and the
/// never-look apps (`NeverLookGuard`, which keeps those apps out of every
/// capture). Window-level effects (language, appearance, the menu bar
/// entry, the island's display, the text box's mode) go to the closures
/// the app sets. What only a starting task reads is kept in `engine`.
@MainActor
public final class SettingsEffectRouter: SettingsEffectSink {
    public var readAloud: ReadAloud?
    public var promptSounds: PromptSounds?
    public var shortcuts: ShortcutBinder?
    public var neverLook: NeverLookGuard?

    public var onLanguage: (AppLanguage) -> Void = { _ in }
    public var onAppearance: (Appearance) -> Void = { _ in }
    public var onMenuBarIcon: (Bool) -> Void = { _ in }
    public var onIslandScreen: (IslandScreen) -> Void = { _ in }
    public var onDefaultMode: (RunMode) -> Void = { _ in }
    /// Voice input settings (spoken language, microphone) for push-to-talk.
    public var onVoiceInput: (VoiceSettings) -> Void = { _ in }
    /// The talk shortcut moved (macOS or another app holds ⌃Space): save it.
    public var onTalkMoved: (Shortcut?) -> Void = { _ in }
    /// Other AI tools allowed or not: the MCP service listens or stops.
    public var onOtherAITools: (Bool) -> Void = { _ in }

    /// The never-look list when the user never edited it.
    public var defaultNeverLook: () -> NeverLookList = { NeverLookList.defaults() }
    /// macOS's own shortcuts, read when shortcuts are registered.
    public var systemShortcuts: () -> SystemShortcutState = {
        SystemShortcutState(symbolicHotKeys: nil, keyboardSources: 1)
    }
    /// Whether moving the talk shortcut was already announced.
    public var talkMovedBefore: () -> Bool = { false }
    public var markTalkMoved: () -> Void = {}

    public private(set) var engine = EngineSettings()
    /// The shortcuts registered now, by action.
    public private(set) var activeShortcuts: [ShortcutAction: Shortcut] = [:]

    public init() {}

    public func apply(_ effect: SettingsEffect) -> [ShortcutNotice] {
        switch effect {
        case .language(let l): onLanguage(l)
        case .appearance(let a): onAppearance(a)
        case .menuBarIcon(let visible): onMenuBarIcon(visible)
        case .islandScreen(let s): onIslandScreen(s)
        case .defaultMode(let m): onDefaultMode(m)
        case .safety(let s): engine.safety = s
        case .takeover(let t): engine.takeover = t
        case .capture(let c):
            engine.capture = c
            neverLook?.setList(c.neverLookApps.map { NeverLookList(bundleIDs: Set($0)) } ?? defaultNeverLook())
        case .voice(let v):
            readAloud?.apply(v)
            promptSounds?.apply(v)
            onVoiceInput(v)
        case .shortcuts(let s):
            return register(s)
        case .models(let m): engine.models = m
        case .otherAITools(let on): onOtherAITools(on)
        }
        return []
    }

    private func register(_ settings: ShortcutSettings) -> [ShortcutNotice] {
        guard let binder = shortcuts else { return [] }
        let report = binder.apply(settings, talkMovedBefore: talkMovedBefore(), system: systemShortcuts())
        activeShortcuts = report.active
        if report.markTalkMoved { markTalkMoved() }
        if let moved = report.saveTalk { onTalkMoved(moved) }
        return report.notices
    }
}
