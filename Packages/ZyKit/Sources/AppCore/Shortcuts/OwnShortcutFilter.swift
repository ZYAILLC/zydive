import Foundation

/// Takes this app's own shortcuts out of the user input that takeover
/// detection sees: pressing ⌃⇧Space to talk or ⇧⌘Space to open the command
/// box never counts as the user taking over, in any state.
///
/// A shortcut starts with its modifiers, before anything shows it is a
/// shortcut. So a modifier press that could still become one of the
/// shortcuts is held back:
/// - the shortcut's key follows: the whole chord is this app's (the held
///   modifiers, the key and its repeats, the key going up, and the
///   modifiers being let go afterwards);
/// - anything else follows (another key, a click, a scroll, pointer
///   motion, a modifier no shortcut uses, all modifiers let go without a
///   key): the held events are passed on first, in order, then that event.
///
/// The hot key itself may be consumed before the event monitor sees its key
/// event; `ownShortcutPressed` / `ownShortcutReleased` (called by the hot key
/// handler) settle the chord the same way. Esc is never a shortcut here.
public struct OwnShortcutFilter: Sendable {
    public var shortcuts: Set<Shortcut>
    /// Modifier presses held back while they may still become a shortcut.
    public private(set) var pending: [ObservedInput] = []
    /// Modifiers currently down, from the last `flagsChanged` event seen.
    public private(set) var modifiers: Set<Shortcut.Modifier> = []
    /// The key of the shortcut being pressed now.
    private var chordKey: UInt16?
    /// The modifiers of the shortcut just pressed: letting them go is part of it.
    private var chordModifiers: Set<Shortcut.Modifier>?

    public init(shortcuts: Set<Shortcut> = []) {
        self.shortcuts = shortcuts
    }

    /// The events to pass on to takeover detection for `e` (none, `e`, or
    /// earlier held events followed by `e`). Events this app posted are
    /// passed through untouched; the caller ignores them anyway.
    public mutating func filter(_ e: ObservedInput) -> [ObservedInput] {
        if e.isOurs { return [e] }
        switch e.kind {
        case .flagsChanged:
            let now = Shortcut.modifiers(fromFlags: e.flags ?? 0)
            modifiers = now
            if let chord = chordModifiers {
                // Letting go of the shortcut's modifiers belongs to the shortcut;
                // adding another one ends it.
                if now.isSubset(of: chord) {
                    if now.isEmpty, chordKey == nil { chordModifiers = nil }
                    return []
                }
                chordModifiers = nil
                chordKey = nil
            }
            if !now.isEmpty, couldStartShortcut(now) {
                pending.append(e)
                return []
            }
            return flush(then: e)
        case .keyDown:
            // A key down that carries its modifier state is the authority
            // (the monitor may have started while a modifier was down).
            if let f = e.flags { modifiers = Shortcut.modifiers(fromFlags: f) }
            if let key = e.keyCode, key != Shortcut.escapeKeyCode {
                if key == chordKey { return [] }  // key repeat of the shortcut
                if shortcuts.contains(Shortcut(keyCode: key, modifiers: modifiers)) {
                    startChord(key: key, modifiers: modifiers)
                    return []
                }
            }
            return flush(then: e)
        case .keyUp:
            if let key = e.keyCode, key == chordKey {
                chordKey = nil
                if modifiers.isEmpty { chordModifiers = nil }
                return []
            }
            return flush(then: e)
        case .mouseDown, .mouseUp, .mouseMove, .mouseDrag, .scroll:
            return flush(then: e)
        }
    }

    /// Held modifier presses older than `limit` seconds at `now`: a modifier
    /// held that long without a key is the user's, not a shortcut. Returns
    /// them for takeover detection and stops holding them.
    public mutating func takeExpired(now: Double, limit: Double = Self.pendingLimit) -> [ObservedInput] {
        guard let first = pending.first, now - first.time >= limit else { return [] }
        defer { pending.removeAll() }
        return pending
    }

    /// How long a modifier press may wait for a shortcut key.
    public static let pendingLimit = 0.6

    /// The hot key handler saw `s` go down (its key event may never reach
    /// the event monitor): the held modifiers were the shortcut's.
    public mutating func ownShortcutPressed(_ s: Shortcut) {
        guard shortcuts.contains(s) else { return }
        startChord(key: s.keyCode, modifiers: s.modifiers)
    }

    /// The hot key handler saw `s` go up.
    public mutating func ownShortcutReleased(_ s: Shortcut) {
        guard chordKey == s.keyCode else { return }
        chordKey = nil
        if modifiers.isEmpty { chordModifiers = nil }
    }

    private mutating func startChord(key: UInt16, modifiers mods: Set<Shortcut.Modifier>) {
        pending.removeAll()
        chordKey = key
        chordModifiers = mods
    }

    private func couldStartShortcut(_ mods: Set<Shortcut.Modifier>) -> Bool {
        shortcuts.contains { !$0.modifiers.isEmpty && mods.isSubset(of: $0.modifiers) }
    }

    private mutating func flush(then e: ObservedInput) -> [ObservedInput] {
        defer { pending.removeAll() }
        return pending + [e]
    }
}
