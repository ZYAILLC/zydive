// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import Foundation

/// System key chords the input path never sends.
///
/// The safety gate refuses them first; this is the second check, right
/// before the keys go out, so no path (accessibility, events to a process,
/// real keyboard events) and no combination of earlier `hold` lines can
/// produce them.
public enum SystemChords {
    public enum Refusal: Equatable, Sendable {
        /// Lock, log out, Force Quit: refused in every mode.
        case session
        /// A system shortcut (app search, app switcher, screenshots, Dock,
        /// VoiceOver, keyboard focus keys) where keys must stay in the target app.
        case appOnly

        public var detail: String {
            switch self {
            case .session: "system chord (lock, log out or Force Quit) is never sent"
            case .appOnly:
                "system shortcut (app search, app switcher, screenshot, Dock, VoiceOver or a focus key) is not sent "
                    + "while keys go only to the target app"
            }
        }
    }

    /// Chords loginwindow handles even when posted to one process
    /// (control+cmd+q posted to one pid locked a Mac): refused in every mode.
    public static let sessionChords: [Set<String>] = [
        ["control", "cmd", "q"], ["cmd", "shift", "q"], ["cmd", "option", "shift", "q"],
        ["cmd", "option", "escape"], ["cmd", "option", "shift", "escape"],
    ]

    /// System shortcuts refused where keys go only to the target app
    /// (background mode, and takeover while only one app is shared).
    public static let appOnlyChords: [Set<String>] =
        [
            ["cmd", "space"], ["cmd", "option", "space"], ["cmd", "tab"], ["cmd", "shift", "tab"],
            ["cmd", "option", "d"], ["cmd", "f5"], ["cmd", "option", "f5"],
            ["control", "f2"], ["control", "f3"], ["control", "f8"],
        ] + ["3", "4", "5"].flatMap { k -> [Set<String>] in [["cmd", "shift", k], ["cmd", "shift", "control", k]] }

    /// The chord as compared: names normalized, right-hand modifiers as
    /// left, fn and globe dropped.
    public static func chordKeys(_ keys: [String]) -> Set<String> {
        Set(
            keys.compactMap { name in
                let k = Keys.normalize(name) ?? name.lowercased()
                let base = k.hasPrefix("right") && k != "right" ? String(k.dropFirst(5)) : k
                return base == "fn" || base == "globe" ? nil : base
            })
    }

    /// Why these keys held down together are never sent, or nil.
    public static func refusal(_ keys: [String], appOnly: Bool) -> Refusal? {
        let set = chordKeys(keys)
        if sessionChords.contains(set) { return .session }
        return appOnly && appOnlyChords.contains(set) ? .appOnly : nil
    }

    /// cmd or control is among `keys`, so typed text would run shortcuts.
    public static func holdsShortcutModifier(_ keys: [String]) -> Bool {
        !chordKeys(keys).isDisjoint(with: ["cmd", "control"])
    }

    /// CGEventFlags bits of cmd and control.
    public static let shortcutFlags: UInt64 = Keys.flags(for: ["cmd", "control"])
}
