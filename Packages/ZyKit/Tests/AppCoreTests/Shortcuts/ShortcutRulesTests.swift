// Portions derived from Freefall (MIT). See NOTICE.
import Foundation
import Testing

@testable import AppCore

@Suite struct ShortcutTests {
    @Test func parsesCombosIntoKeyAndModifiers() throws {
        let s = try #require(Shortcut("ctrl+shift+space"))
        #expect(s.keyCode == 49 && s.modifiers == [.control, .shift])
        #expect(Shortcut("⌘⇧") == nil)  // no key
        #expect(Shortcut("cmd+shift") == nil)  // modifiers only
        #expect(Shortcut("a+b") == nil)  // two keys
        #expect(Shortcut("cmd+nosuchkey") == nil)
        #expect(Shortcut("rightcmd+k") == Shortcut(keyCode: 40, modifiers: [.cmd]))
    }

    @Test func carbonAndEventFlagsMatchTheSystemValues() {
        let s = Shortcut(keyCode: 49, modifiers: [.control, .shift])
        // controlKey 0x1000 | shiftKey 0x0200
        #expect(s.carbonModifiers == 0x1200)
        #expect(s.flags == 0x0004_0000 | 0x0002_0000)
        // Caps lock, fn and the left/right bits are not modifiers of a shortcut.
        #expect(Shortcut.modifiers(fromFlags: 0x0001_0000 | 0x0080_0000 | 0x0004_0000 | 0x1) == [.control])
    }

    @Test func namedKeysAreTranslatedByTheirTableKey() {
        #expect(Shortcut.defaultTalk.key == .named("space"))
        #expect(Shortcut.defaultTalk.key.l10nKey == "settings.shortcuts.key.space")
        #expect(Shortcut(keyCode: 40, modifiers: [.cmd]).key == .character("K"))
        #expect(Shortcut(keyCode: 122, modifiers: []).key == .character("F1"))
        #expect(Shortcut(keyCode: 200, modifiers: []).key == .code(200))
        let shown = Shortcut.defaultOpenBox.display { $0 == .named("space") ? "空格" : "?" }
        #expect(shown == "⇧⌘空格")
    }
}

@Suite struct ShortcutRulesTests {
    @Test func escIsKeptForStopping() {
        let esc = Shortcut(keyCode: 53, modifiers: [.cmd])
        #expect(ShortcutRules.conflict(esc, for: .stop)?.reason == .escapeIsReserved)
        #expect(!ShortcutRules.allowed(esc, for: .stop))
    }

    @Test func plainKeysNeedAModifierExceptFunctionKeys() {
        #expect(ShortcutRules.conflict(Shortcut(keyCode: 0, modifiers: [.shift]), for: .talk)?.reason == .needsModifier)
        #expect(ShortcutRules.conflict(Shortcut(keyCode: 105, modifiers: []), for: .talk) == nil)  // F13
    }

    @Test func eachActionNeedsItsOwnKeys() {
        let s = Shortcut(keyCode: 40, modifiers: [.option, .cmd])
        let c = ShortcutRules.conflict(s, for: .stop, others: [.talk: s, .stop: s])
        #expect(c == ShortcutConflict(reason: .usedByThisApp(.talk), blocking: true))
        #expect(c?.l10nKey == "settings.shortcuts.conflict.ownShortcut.talk")
        // The action's own current value is not a conflict.
        #expect(ShortcutRules.conflict(s, for: .stop, others: [.stop: s]) == nil)
    }

    @Test func systemShortcutsAreRefusedAndInputSourceOnesWarned() throws {
        let spotlight = try #require(Shortcut("cmd+space"))
        #expect(ShortcutRules.conflict(spotlight, for: .openBox) == ShortcutConflict(reason: .system(.spotlight), blocking: true))
        #expect(ShortcutRules.conflict(spotlight, for: .openBox)?.l10nKey == "settings.shortcuts.conflict.system.spotlight")
        // ⌃Space: a warning, and only where macOS really switches sources with it.
        let c = ShortcutRules.conflict(Shortcut.defaultTalk, for: .talk)
        #expect(c == ShortcutConflict(reason: .system(.previousInputSource), blocking: false))
        #expect(ShortcutRules.allowed(Shortcut.defaultTalk, for: .talk))
        let one = SystemShortcutState(symbolicHotKeys: nil, keyboardSources: 1)
        #expect(ShortcutRules.conflict(Shortcut.defaultTalk, for: .talk, system: one) == nil)
        let two = SystemShortcutState(symbolicHotKeys: nil, keyboardSources: 2)
        #expect(ShortcutRules.conflict(Shortcut.defaultTalk, for: .talk, system: two)?.blocking == false)
    }

    @Test func theDefaultsPassTheRules() {
        let defaults = ShortcutSettings()
        #expect(defaults.openBox == Shortcut.defaultOpenBox && defaults.talk == nil && defaults.stop == nil)
        #expect(ShortcutRules.conflict(Shortcut.defaultOpenBox, for: .openBox, others: [.talk: SystemShortcuts.fallbackTalk]) == nil)
    }
}

@Suite struct TalkKeyGestureTests {
    @Test func holdingTalksUntilRelease() {
        var g = TalkKeyGesture()
        #expect(g.pressed(at: 1.0) == .start)
        #expect(g.pressed(at: 1.1) == nil)  // key repeat
        #expect(g.released(at: 2.0) == .finish)
        #expect(!g.isListening)
    }

    @Test func aShortTapStartsAndTheNextTapEnds() {
        var g = TalkKeyGesture()
        #expect(g.pressed(at: 1.0) == .start)
        #expect(g.released(at: 1.2) == .keepListening)  // 0.2 s: a tap, keep listening
        #expect(g.isListening)
        #expect(g.pressed(at: 4.0) == .finish)
        #expect(g.released(at: 4.1) == nil)
        #expect(!g.isListening)
        // Exactly 0.25 s is a hold.
        #expect(g.pressed(at: 5.0) == .start)
        #expect(g.released(at: 5.25) == .finish)
    }

    @Test func resetForgetsALatchedTap() {
        var g = TalkKeyGesture()
        _ = g.pressed(at: 0)
        _ = g.released(at: 0.1)
        g.reset()
        #expect(g.pressed(at: 1) == .start)
    }
}
