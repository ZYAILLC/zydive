// Portions derived from Freefall (MIT). See NOTICE.
import Foundation
import Testing

@testable import AppCore

/// On a Mac with several keyboard input sources, macOS switches the source
/// on ⌃Space, so holding the default talk shortcut would change the layout
/// instead of talking. The talk shortcut moves to ⌃⇧Space and the user is told.
@Suite struct SystemShortcutsTests {
    let controlSpace = Shortcut(keyCode: 49, modifiers: [.control])
    let controlShiftSpace = Shortcut(keyCode: 49, modifiers: [.control, .shift])

    /// ABC plus Pinyin, as `com.apple.HIToolbox` lists them on a Chinese setup.
    let abcAndPinyin: [[String: Any]] = [
        ["InputSourceKind": "Keyboard Layout", "KeyboardLayout ID": 252, "KeyboardLayout Name": "ABC"],
        ["Bundle ID": "com.apple.inputmethod.SCIM", "Input Mode": "com.apple.inputmethod.SCIM.ITABC", "InputSourceKind": "Input Mode"],
        ["Bundle ID": "com.apple.inputmethod.SCIM", "InputSourceKind": "Keyboard Input Method"],
        ["Bundle ID": "com.apple.CharacterPaletteIM", "InputSourceKind": "Non Keyboard Input Method"],
    ]

    func hotKey(enabled: Bool, key: Int, flags: Int) -> [String: Any] {
        ["enabled": enabled, "value": ["parameters": [32, key, flags], "type": "standard"]]
    }

    @Test func readsTheInputSourceShortcutsMacOSHolds() {
        let table: [String: Any] = [
            "60": hotKey(enabled: true, key: 49, flags: 262_144), "61": hotKey(enabled: true, key: 49, flags: 786_432),
        ]
        #expect(
            SystemShortcuts.inputSourceShortcuts(symbolicHotKeys: table)
                == [controlSpace, Shortcut(keyCode: 49, modifiers: [.control, .option])])
    }

    @Test func aMacThatNeverChangedThemHasTheMacOSDefaults() {
        #expect(SystemShortcuts.inputSourceShortcuts(symbolicHotKeys: nil).contains(controlSpace))
        #expect(SystemShortcuts.inputSourceShortcuts(symbolicHotKeys: [:]).contains(controlSpace))
    }

    @Test func aDisabledOrMovedShortcutIsNotHeld() {
        let off: [String: Any] = ["60": hotKey(enabled: false, key: 49, flags: 262_144)]
        #expect(!SystemShortcuts.holds(controlSpace, symbolicHotKeys: off, keyboardSources: 3))
        let moved: [String: Any] = ["60": hotKey(enabled: true, key: 49, flags: 1_048_576)]
        #expect(!SystemShortcuts.holds(controlSpace, symbolicHotKeys: moved, keyboardSources: 3))
    }

    @Test func countsTheSourcesTheUserCanSwitchBetween() {
        // ABC and Pinyin: the method is counted through its mode, once.
        #expect(SystemShortcuts.keyboardSources(abcAndPinyin) == 2)
        // Pinyin alone (its method plus its mode) is one source: ⌃Space does nothing.
        #expect(SystemShortcuts.keyboardSources(Array(abcAndPinyin.dropFirst())) == 1)
        // A method without modes counts by itself.
        let thirdParty: [[String: Any]] = [
            ["InputSourceKind": "Keyboard Layout", "KeyboardLayout Name": "U.S."],
            ["Bundle ID": "com.example.ime", "InputSourceKind": "Keyboard Input Method"],
        ]
        #expect(SystemShortcuts.keyboardSources(thirdParty) == 2)
        #expect(SystemShortcuts.keyboardSources(nil) == 0)
    }

    @Test func oneKeyboardKeepsControlSpace() {
        let one = SystemShortcutState(symbolicHotKeys: nil, enabledInputSources: [abcAndPinyin[0]])
        let r = TalkShortcutChoice.resolve(saved: nil, movedBefore: false, system: one)
        #expect(r.talk == controlSpace && r.notice == nil && r.save == nil && !r.markMoved)
    }

    @Test func pinyinAndABCMoveTheDefaultToControlShiftSpaceAndSaySoOnce() {
        let chinese = SystemShortcutState(symbolicHotKeys: nil, enabledInputSources: abcAndPinyin)
        let first = TalkShortcutChoice.resolve(saved: nil, movedBefore: false, system: chinese)
        #expect(first.talk == controlShiftSpace)
        #expect(first.notice == .talkMoved(from: controlSpace, to: controlShiftSpace))
        #expect(first.notice?.l10nKey == "settings.shortcuts.notice.talkMoved")
        #expect(first.markMoved && first.save == nil)  // still the default, not a saved choice
        let later = TalkShortcutChoice.resolve(saved: nil, movedBefore: true, system: chinese)
        #expect(later.talk == controlShiftSpace && later.notice == nil && !later.markMoved)
    }

    @Test func aSavedControlSpaceMovesOnceThenAChosenOneIsKept() {
        let chinese = SystemShortcutState(symbolicHotKeys: nil, keyboardSources: 5)
        let first = TalkShortcutChoice.resolve(saved: controlSpace, movedBefore: false, system: chinese)
        #expect(first.talk == controlShiftSpace && first.save == controlShiftSpace && first.markMoved)
        #expect(first.notice == .talkMoved(from: controlSpace, to: controlShiftSpace))
        // The user picked ⌃Space again on purpose after being told.
        let again = TalkShortcutChoice.resolve(saved: controlSpace, movedBefore: true, system: chinese)
        #expect(again.talk == controlSpace && again.notice == nil && again.save == nil)
    }

    @Test func aSavedControlSpaceStaysWhereMacOSDoesNotHoldIt() {
        let off: [String: Any] = ["60": hotKey(enabled: false, key: 49, flags: 262_144)]
        let state = SystemShortcutState(symbolicHotKeys: off, keyboardSources: 4)
        let r = TalkShortcutChoice.resolve(saved: controlSpace, movedBefore: false, system: state)
        #expect(r.talk == controlSpace && r.notice == nil && !r.markMoved)
    }

    @Test func aSavedOtherShortcutIsLeftAlone() {
        let mine = Shortcut(keyCode: 40, modifiers: [.option, .cmd])
        let r = TalkShortcutChoice.resolve(
            saved: mine, movedBefore: false, system: SystemShortcutState(symbolicHotKeys: nil, keyboardSources: 5))
        #expect(r.talk == mine && r.notice == nil && r.save == nil)
    }

    @Test func theFallbackIsFreeOfConflicts() {
        let chinese = SystemShortcutState(symbolicHotKeys: nil, keyboardSources: 2)
        #expect(!chinese.holds(SystemShortcuts.fallbackTalk))
        #expect(ShortcutRules.conflict(SystemShortcuts.fallbackTalk, for: .talk, system: chinese) == nil)
        #expect(SystemShortcuts.fallbackTalk.display { _ in "Space" } == "⌃⇧Space")
    }
}
