import Foundation
import Testing

@testable import AppCore

/// This app's own shortcuts must never reach takeover detection, while
/// every other key, click or modifier still does, in order.
@Suite struct OwnShortcutFilterTests {
    static let ctrl: UInt64 = 0x0004_0000
    static let shift: UInt64 = 0x0002_0000
    static let cmd: UInt64 = 0x0010_0000
    let talk = SystemShortcuts.fallbackTalk  // ⌃⇧Space
    let open = Shortcut.defaultOpenBox  // ⇧⌘Space

    func flags(_ f: UInt64, at t: Double) -> ObservedInput { ObservedInput(kind: .flagsChanged, time: t, flags: f) }
    func down(_ k: UInt16, at t: Double, flags f: UInt64? = nil) -> ObservedInput {
        ObservedInput(kind: .keyDown, keyCode: k, time: t, flags: f)
    }
    func up(_ k: UInt16, at t: Double) -> ObservedInput { ObservedInput(kind: .keyUp, keyCode: k, time: t) }

    func run(_ f: inout OwnShortcutFilter, _ events: [ObservedInput]) -> [ObservedInput] {
        events.flatMap { f.filter($0) }
    }

    @Test func theWholeChordOfAnOwnShortcutIsDropped() {
        var f = OwnShortcutFilter(shortcuts: [talk, open])
        let passed = run(&f, [
            flags(Self.ctrl, at: 1.00), flags(Self.ctrl | Self.shift, at: 1.02),
            down(49, at: 1.05), down(49, at: 1.10),  // with a key repeat
            up(49, at: 1.40), flags(Self.shift, at: 1.45), flags(0, at: 1.50),
        ])
        #expect(passed.isEmpty)
        #expect(f.pending.isEmpty)
    }

    @Test func aModifierFollowedByAnythingElseIsPassedOnInOrder() {
        var f = OwnShortcutFilter(shortcuts: [talk])
        let click = ObservedInput(kind: .mouseDown, time: 2.1, x: 10, y: 10)
        let passed = run(&f, [flags(Self.ctrl, at: 2.0), click])
        #expect(passed == [flags(Self.ctrl, at: 2.0), click])
        // Another key with the same modifiers: ⌃C is the user's.
        var g = OwnShortcutFilter(shortcuts: [talk])
        let typed = run(&g, [flags(Self.ctrl, at: 3.0), down(8, at: 3.1)])
        #expect(typed.map(\.kind) == [.flagsChanged, .keyDown])
        // A modifier tapped alone and let go is the user's too.
        var h = OwnShortcutFilter(shortcuts: [talk])
        #expect(run(&h, [flags(Self.ctrl, at: 4.0), flags(0, at: 4.2)]).count == 2)
    }

    @Test func aModifierNoShortcutUsesIsNotHeldBack() {
        var f = OwnShortcutFilter(shortcuts: [talk])
        let option: UInt64 = 0x0008_0000
        #expect(f.filter(flags(option, at: 1)) == [flags(option, at: 1)])
        #expect(f.filter(flags(Self.cmd, at: 2)) == [flags(Self.cmd, at: 2)])
    }

    @Test func escIsNeverAShortcut() {
        let weird = Shortcut(keyCode: 53, modifiers: [.control])
        var f = OwnShortcutFilter(shortcuts: [weird])
        let passed = run(&f, [flags(Self.ctrl, at: 1), down(53, at: 1.1)])
        #expect(passed.map(\.kind) == [.flagsChanged, .keyDown])
    }

    /// The hot key may be consumed before the event monitor sees its key:
    /// the hot key handler settles the chord instead.
    @Test func aHotKeyReportedByTheHandlerSettlesTheChord() {
        var f = OwnShortcutFilter(shortcuts: [talk])
        #expect(f.filter(flags(Self.ctrl, at: 1.0)).isEmpty)
        #expect(f.filter(flags(Self.ctrl | Self.shift, at: 1.02)).isEmpty)
        f.ownShortcutPressed(talk)
        #expect(f.pending.isEmpty)
        f.ownShortcutReleased(talk)
        #expect(f.filter(flags(Self.ctrl, at: 1.6)).isEmpty)
        #expect(f.filter(flags(0, at: 1.7)).isEmpty)
        // Afterwards the user's own ⌃-click counts again.
        let click = ObservedInput(kind: .mouseDown, time: 3, x: 1, y: 1)
        #expect(run(&f, [flags(Self.ctrl, at: 2.9), click]).count == 2)
    }

    @Test func aKeyDownCarriesTheModifierStateWhenTheMonitorMissedTheFlags() {
        // The monitor started while ⌃⇧ were already down.
        var f = OwnShortcutFilter(shortcuts: [talk])
        #expect(f.filter(down(49, at: 1, flags: Self.ctrl | Self.shift)).isEmpty)
        #expect(f.filter(up(49, at: 1.2)).isEmpty)
        #expect(f.filter(flags(0, at: 1.3)).isEmpty)
    }

    @Test func aModifierHeldTooLongWithoutAKeyIsTheUsers() {
        var f = OwnShortcutFilter(shortcuts: [talk])
        #expect(f.filter(flags(Self.ctrl, at: 1.0)).isEmpty)
        #expect(f.takeExpired(now: 1.3).isEmpty)
        #expect(f.takeExpired(now: 1.0 + OwnShortcutFilter.pendingLimit) == [flags(Self.ctrl, at: 1.0)])
        #expect(f.pending.isEmpty)
    }

    @Test func addingAnotherModifierDuringTheChordEndsIt() {
        var f = OwnShortcutFilter(shortcuts: [talk])
        _ = run(&f, [flags(Self.ctrl | Self.shift, at: 1), down(49, at: 1.05), up(49, at: 1.2)])
        let passed = f.filter(flags(Self.ctrl | Self.shift | Self.cmd, at: 1.3))
        #expect(passed.map(\.kind) == [.flagsChanged])
    }

    @Test func ourOwnPostedEventsPassUntouched() {
        var f = OwnShortcutFilter(shortcuts: [talk])
        let posted = ObservedInput(kind: .flagsChanged, userData: InputEventTag.userData, time: 1, flags: Self.ctrl)
        #expect(f.filter(posted) == [posted])
        #expect(f.pending.isEmpty)
    }
}
