// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// Why a shortcut is a poor choice. A `blocking` conflict is refused in
/// Settings; a warning is shown but the shortcut is kept.
public struct ShortcutConflict: Hashable, Sendable {
    public enum Reason: Hashable, Sendable {
        /// Esc is kept for stopping (Esc twice always stops everything).
        case escapeIsReserved
        /// Without ⌃, ⌥ or ⌘ normal typing would trigger it.
        case needsModifier
        /// Another of this app's shortcuts already uses it.
        case usedByThisApp(ShortcutAction)
        /// macOS or nearly every app uses it; `use` names what for.
        case system(SystemUse)
    }

    /// The macOS and common app functions a shortcut can collide with.
    public enum SystemUse: String, Hashable, Sendable, CaseIterable {
        case spotlight, finderSearch, emojiAndSymbols, appSwitcher, windowSwitcher, quit, logOut, lockScreen
        case forceQuit, closeWindow, hide, hideOthers, minimize, settings, fullScreen, copy, paste, cut, undo, redo
        case selectAll, save, print, new, open, find, newTab, screenshot, help, missionControl, appExpose
        case switchSpaces, previousInputSource, nextInputSource
    }

    public var reason: Reason
    public var blocking: Bool

    /// The interface string key of the explanation, e.g.
    /// `settings.shortcuts.conflict.system.spotlight`.
    public var l10nKey: String {
        switch reason {
        case .escapeIsReserved: "settings.shortcuts.conflict.escape"
        case .needsModifier: "settings.shortcuts.conflict.needsModifier"
        case .usedByThisApp(let a): "settings.shortcuts.conflict.ownShortcut." + a.rawValue
        case .system(let use): "settings.shortcuts.conflict.system." + use.rawValue
        }
    }
}

/// Which shortcuts are safe to use.
public enum ShortcutRules {
    struct Known {
        var combo: String
        var use: ShortcutConflict.SystemUse
        var blocking = true
    }

    /// Common macOS system and app shortcuts (US layout key codes).
    static let known: [Known] = [
        Known(combo: "cmd+space", use: .spotlight),
        Known(combo: "option+cmd+space", use: .finderSearch),
        Known(combo: "control+cmd+space", use: .emojiAndSymbols),
        Known(combo: "cmd+tab", use: .appSwitcher),
        Known(combo: "shift+cmd+tab", use: .appSwitcher),
        Known(combo: "cmd+`", use: .windowSwitcher),
        Known(combo: "cmd+q", use: .quit),
        Known(combo: "shift+cmd+q", use: .logOut),
        Known(combo: "control+cmd+q", use: .lockScreen),
        Known(combo: "option+cmd+escape", use: .forceQuit),
        Known(combo: "cmd+w", use: .closeWindow),
        Known(combo: "cmd+h", use: .hide),
        Known(combo: "option+cmd+h", use: .hideOthers),
        Known(combo: "cmd+m", use: .minimize),
        Known(combo: "cmd+,", use: .settings),
        Known(combo: "control+cmd+f", use: .fullScreen),
        Known(combo: "cmd+c", use: .copy),
        Known(combo: "cmd+v", use: .paste),
        Known(combo: "cmd+x", use: .cut),
        Known(combo: "cmd+z", use: .undo),
        Known(combo: "shift+cmd+z", use: .redo),
        Known(combo: "cmd+a", use: .selectAll),
        Known(combo: "cmd+s", use: .save),
        Known(combo: "cmd+p", use: .print),
        Known(combo: "cmd+n", use: .new),
        Known(combo: "cmd+o", use: .open),
        Known(combo: "cmd+f", use: .find),
        Known(combo: "cmd+t", use: .newTab),
        Known(combo: "shift+cmd+3", use: .screenshot),
        Known(combo: "shift+cmd+4", use: .screenshot),
        Known(combo: "shift+cmd+5", use: .screenshot),
        Known(combo: "shift+cmd+/", use: .help),
        Known(combo: "control+up", use: .missionControl),
        Known(combo: "control+down", use: .appExpose),
        Known(combo: "control+left", use: .switchSpaces),
        Known(combo: "control+right", use: .switchSpaces),
        // Only with more than one keyboard input source; `SystemShortcuts` checks this Mac.
        Known(combo: "control+space", use: .previousInputSource, blocking: false),
        Known(combo: "control+option+space", use: .nextInputSource, blocking: false),
    ]

    static let table: [Shortcut: Known] = {
        var t: [Shortcut: Known] = [:]
        for k in known {
            if let s = Shortcut(k.combo) { t[s] = k }
        }
        return t
    }()

    /// Nil when `s` is fine for `action`. `others` are this app's other
    /// shortcuts by action. With `system`, the input-source shortcuts warn
    /// only on a Mac where macOS really switches sources with them.
    public static func conflict(
        _ s: Shortcut, for action: ShortcutAction, others: [ShortcutAction: Shortcut] = [:],
        system: SystemShortcutState? = nil
    ) -> ShortcutConflict? {
        if s.keyCode == Shortcut.escapeKeyCode {
            return ShortcutConflict(reason: .escapeIsReserved, blocking: true)
        }
        for (other, o) in others.sorted(by: { $0.key.rawValue < $1.key.rawValue }) where other != action && o == s {
            return ShortcutConflict(reason: .usedByThisApp(other), blocking: true)
        }
        if s.modifiers.subtracting([.shift]).isEmpty, !s.isFunctionKey {
            return ShortcutConflict(reason: .needsModifier, blocking: true)
        }
        if let k = table[s] {
            // The input-source shortcuts conflict only where macOS acts on them here.
            if !k.blocking, let system, !system.holds(s) { return nil }
            return ShortcutConflict(reason: .system(k.use), blocking: k.blocking)
        }
        return nil
    }

    /// True when Settings may save `s` for `action`.
    public static func allowed(
        _ s: Shortcut, for action: ShortcutAction, others: [ShortcutAction: Shortcut] = [:],
        system: SystemShortcutState? = nil
    ) -> Bool {
        !(conflict(s, for: action, others: others, system: system)?.blocking ?? false)
    }
}
