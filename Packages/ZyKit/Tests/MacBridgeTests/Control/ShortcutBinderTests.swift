import AppCore
import CoreGraphics
import Foundation
import TestSupport
import Testing

@testable import MacBridge

/// Registering the app's shortcuts, with a fake registrar: nothing global
/// is registered, so the user's own ⌃Space and ⇧⌘Space stay untouched.
@MainActor @Suite struct ShortcutBinderTests {
    let controlSpace = Shortcut.defaultTalk
    let controlShiftSpace = SystemShortcuts.fallbackTalk
    let chinese = SystemShortcutState(symbolicHotKeys: nil, keyboardSources: 2)
    let english = SystemShortcutState(symbolicHotKeys: nil, keyboardSources: 1)

    @Test func controlSpaceHeldByMacOSSwitchesToControlShiftSpaceAndSaysSo() {
        let keys = FakeHotKeys()
        var events: [ShortcutBinder.Event] = []
        let binder = ShortcutBinder(registrar: keys, clock: ManualClock(), monitor: nil) { events.append($0) }
        let report = binder.apply(ShortcutSettings(), talkMovedBefore: false, system: chinese)
        #expect(report.active[.talk] == controlShiftSpace)
        #expect(report.active[.openBox] == Shortcut.defaultOpenBox)
        #expect(report.notices == [.talkMoved(from: controlSpace, to: controlShiftSpace)])
        #expect(report.markTalkMoved && report.saveTalk == nil)
        #expect(!keys.attempts.contains(controlSpace))  // never even tried to take ⌃Space from macOS
        #expect(Set(keys.registered.values) == [controlShiftSpace, Shortcut.defaultOpenBox])
        // The next launch: same keys, no second notice.
        let again = binder.apply(ShortcutSettings(), talkMovedBefore: true, system: chinese)
        #expect(again.active[.talk] == controlShiftSpace && again.notices.isEmpty)
        _ = events
    }

    @Test func oneKeyboardKeepsControlSpace() {
        let keys = FakeHotKeys()
        let binder = ShortcutBinder(registrar: keys, clock: ManualClock(), monitor: nil) { _ in }
        let report = binder.apply(ShortcutSettings(), talkMovedBefore: false, system: english)
        #expect(report.active[.talk] == controlSpace && report.notices.isEmpty)
    }

    @Test func controlSpaceTakenByAnotherAppAlsoMovesTalk() {
        let keys = FakeHotKeys()
        keys.taken = [controlSpace]
        let binder = ShortcutBinder(registrar: keys, clock: ManualClock(), monitor: nil) { _ in }
        let report = binder.apply(ShortcutSettings(talk: controlSpace), talkMovedBefore: false, system: english)
        #expect(report.active[.talk] == controlShiftSpace)
        #expect(report.notices == [.talkMoved(from: controlSpace, to: controlShiftSpace)])
        #expect(report.saveTalk == controlShiftSpace && report.markTalkMoved)
        // Still taken on a later launch with the default: moved again, told only once.
        let later = binder.apply(ShortcutSettings(), talkMovedBefore: true, system: english)
        #expect(later.active[.talk] == controlShiftSpace && later.notices.isEmpty)
        // A ⌃Space the user picked again after the move stays theirs: reported as taken.
        let chosen = binder.apply(ShortcutSettings(talk: controlSpace), talkMovedBefore: true, system: english)
        #expect(chosen.active[.talk] == nil && chosen.notices == [.taken(.talk, controlSpace)])
    }

    @Test func aTakenShortcutIsReportedAndLeftOut() {
        let keys = FakeHotKeys()
        let mine = Shortcut(keyCode: 40, modifiers: [.option, .cmd])
        keys.taken = [mine]
        let binder = ShortcutBinder(registrar: keys, clock: ManualClock(), monitor: nil) { _ in }
        let report = binder.apply(ShortcutSettings(stop: mine), talkMovedBefore: false, system: english)
        #expect(report.active[.stop] == nil)
        #expect(report.notices == [.taken(.stop, mine)])
        #expect(report.notices[0].l10nKey == "settings.shortcuts.notice.taken.stop")
    }

    @Test func holdToTalkAndTapToToggle() {
        let keys = FakeHotKeys()
        let clock = ManualClock()
        var events: [ShortcutBinder.Event] = []
        let binder = ShortcutBinder(registrar: keys, clock: clock, monitor: nil) { events.append($0) }
        _ = binder.apply(ShortcutSettings(stop: Shortcut(keyCode: 47, modifiers: [.control, .option, .cmd])), talkMovedBefore: true, system: chinese)
        keys.fire(controlShiftSpace, pressed: true)
        clock.advance(by: 1)
        keys.fire(controlShiftSpace, pressed: false)
        keys.fire(controlShiftSpace, pressed: true)
        clock.advance(by: 0.1)
        keys.fire(controlShiftSpace, pressed: false)  // a tap: keeps listening
        clock.advance(by: 3)
        keys.fire(controlShiftSpace, pressed: true)
        keys.fire(controlShiftSpace, pressed: false)
        keys.fire(Shortcut.defaultOpenBox, pressed: true)
        keys.fire(Shortcut.defaultOpenBox, pressed: false)
        keys.fire(Shortcut(keyCode: 47, modifiers: [.control, .option, .cmd]), pressed: true)
        #expect(events == [.talk(.start), .talk(.finish), .talk(.start), .talk(.keepListening), .talk(.finish), .openBox, .stop])
    }

    /// Pressing our own hot keys while a takeover-mode task works is not a
    /// takeover, whether or not the event monitor sees the key itself.
    @Test func ownHotKeysAreNotATakeover() {
        let rig = TapRig()
        rig.tap.start()
        rig.tap.setTask(.init(state: .working, mode: .takeover, target: 4242))
        let keys = FakeHotKeys()
        let binder = ShortcutBinder(registrar: keys, clock: rig.clock, monitor: rig.tap) { _ in }
        _ = binder.apply(ShortcutSettings(), talkMovedBefore: false, system: chinese)
        let ctrl: UInt64 = 0x0004_0000, shift: UInt64 = 0x0002_0000, cmd: UInt64 = 0x0010_0000

        // The monitor sees the whole chord.
        rig.send(.flagsChanged, SyntheticEvents.flags(ctrl))
        rig.send(.flagsChanged, SyntheticEvents.flags(ctrl | shift))
        rig.send(.keyDown, SyntheticEvents.key(49, down: true, flags: ctrl | shift))
        keys.fire(controlShiftSpace, pressed: true)
        rig.send(.keyUp, SyntheticEvents.key(49, down: false, flags: ctrl | shift), after: 0.5)
        keys.fire(controlShiftSpace, pressed: false)
        rig.send(.flagsChanged, SyntheticEvents.flags(shift))
        rig.send(.flagsChanged, SyntheticEvents.flags(0))

        // The hot key is consumed: the monitor sees only the modifiers.
        rig.send(.flagsChanged, SyntheticEvents.flags(shift), after: 1)
        rig.send(.flagsChanged, SyntheticEvents.flags(shift | cmd))
        keys.fire(Shortcut.defaultOpenBox, pressed: true)
        keys.fire(Shortcut.defaultOpenBox, pressed: false)
        rig.send(.flagsChanged, SyntheticEvents.flags(0), after: 0.2)
        rig.tap.tick()

        #expect(rig.log.takeovers.isEmpty)
        #expect(!rig.stop.isStopped)

        // The user's own ⌃-click right after still takes over.
        rig.send(.flagsChanged, SyntheticEvents.flags(ctrl), after: 1)
        rig.send(.leftMouseDown, SyntheticEvents.mouse(.leftMouseDown, x: 300, y: 300))
        #expect(rig.log.takeovers.count == 1 && rig.stop.isStopped)
    }
}
