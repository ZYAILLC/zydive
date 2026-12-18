import AppCore
import AppKit
import LegacyCapture
import Testing

@testable import MacBridge

@Suite struct IslandPlacementTests {
    let laptop = ScreenMetrics.notchedLaptop
    let external = ScreenMetrics.external

    @Test func findsTheNotch() throws {
        let n = try #require(IslandPlacement.notchRect(laptop))
        #expect(n == CGRect(x: 771.5, y: 1085, width: 185, height: 32))
        #expect(IslandPlacement.notchRect(external) == nil)
        // Auxiliary areas given relative to a screen that is not at the origin.
        var moved = laptop
        moved.frame.origin.x = -1728
        moved.visibleFrame.origin.x = -1728
        let m = try #require(IslandPlacement.notchRect(moved))
        #expect(m.minX == 771.5 - 1728)
    }

    /// Under a notch: top edge on the screen's top, as tall as the notch,
    /// at least the notch plus 50 pt on each side, centred on the notch.
    @Test func notchLayout() {
        let l = IslandPlacement.layout(for: laptop)
        #expect(l.style == .notch)
        #expect(l.headerHeight == 32)
        #expect(l.topInset == 0)
        #expect(l.width(for: .idle) == 290)
        #expect(l.width(for: .listening) == 520)
        #expect(l.maxHeight == (1117 * 0.6).rounded(.down))
        let panel = IslandPlacement.panelFrame(laptop, l)
        #expect(panel.maxY == laptop.frame.maxY)
        #expect(panel.midX == 864)
        // Content beside the notch gets what is left on each side.
        #expect(l.sideWidth(for: .acting) == CGFloat(120.5))  // (470 - 185) / 2 - 16 - 6
        // A wide notch widens a narrow state.
        var wide = laptop
        wide.auxiliaryTopLeft = CGRect(x: 0, y: 1085, width: 700, height: 32)
        wide.auxiliaryTopRight = CGRect(x: 1028, y: 1085, width: 700, height: 32)
        #expect(IslandPlacement.layout(for: wide).width(for: .idle) == CGFloat(428))  // 328 + 2 * 50
    }

    /// Without a notch: a capsule 12 pt below the menu bar, 360 wide when idle.
    @Test func capsuleLayout() {
        let l = IslandPlacement.layout(for: external)
        #expect(l.style == .capsule)
        #expect(l.topInset == CGFloat(37))
        #expect(l.width(for: .idle) == 360)
        #expect(l.width(for: .question) == 420)
        let panel = IslandPlacement.panelFrame(external, l)
        #expect(panel.midX == external.frame.midX)
        #expect(panel.maxY == external.frame.maxY)
        // Menu bar hidden: 12 pt from the top.
        var hidden = external
        hidden.visibleFrame = hidden.frame
        #expect(IslandPlacement.layout(for: hidden).topInset == 12)
    }

    @Test func panelStaysOnItsScreen() {
        var narrow = external
        narrow.frame = CGRect(x: 0, y: 0, width: 500, height: 800)
        narrow.visibleFrame = narrow.frame
        let l = IslandPlacement.layout(for: narrow)
        let p = IslandPlacement.panelFrame(narrow, l)
        #expect(p.minX >= 0 || p.width > 500)
    }

    @Test func coordinateConversions() {
        let panel = CGRect(x: 100, y: 500, width: 600, height: 400)
        let island = IslandPlacement.islandFrame(panel: panel, local: CGRect(x: 65, y: 0, width: 470, height: 200))
        #expect(island == CGRect(x: 165, y: 700, width: 470, height: 200))
        #expect(IslandPlacement.quartz(island, primaryHeight: 1117) == CGRect(x: 165, y: 217, width: 470, height: 200))
    }

    /// Clicks inside the shape hit it; the transparent corners next to the
    /// rounded bottom corners do not.
    @Test func hitTestFollowsTheShape() {
        let notch = IslandPlacement.layout(for: laptop)
        let r = CGRect(x: 0, y: 0, width: 470, height: 200)  // y-up: bottom at 0
        #expect(IslandPlacement.hit(CGPoint(x: 235, y: 100), island: r, layout: notch))
        #expect(IslandPlacement.hit(CGPoint(x: 1, y: 199), island: r, layout: notch))  // square top corner
        #expect(!IslandPlacement.hit(CGPoint(x: 1, y: 1), island: r, layout: notch))  // rounded bottom corner
        #expect(!IslandPlacement.hit(CGPoint(x: 469, y: 1), island: r, layout: notch))
        #expect(!IslandPlacement.hit(CGPoint(x: 235, y: -10), island: r, layout: notch))
        let capsule = IslandPlacement.layout(for: external)
        #expect(!IslandPlacement.hit(CGPoint(x: 1, y: 199), island: r, layout: capsule))  // rounded top corner
        #expect(IslandPlacement.hit(CGPoint(x: 30, y: 30), island: r, layout: capsule))
        #expect(!IslandPlacement.hit(CGPoint(x: 5, y: 5), island: .null, layout: capsule))
    }
}

/// A stand-in for the panel: records what the tracker sets.
@MainActor final class FakeClickWindow: ClickThroughWindow {
    var ignoresMouseEvents = true
    let windowNumber: Int
    var changes = 0
    init(number: Int = 424_242) { windowNumber = number }
}

@MainActor @Suite(.serialized) struct PointerTrackerTests {
    let layout = IslandPlacement.layout(for: .notchedLaptop)
    /// A 470 × 200 island under the notch (Cocoa y-up).
    let island = CGRect(x: 629, y: 917, width: 470, height: 200)

    func tracker(_ window: FakeClickWindow, pointer: @escaping () -> CGPoint, shape: IslandShape?) -> PointerTracker {
        PointerTracker(window: window, pointer: pointer, shape: { shape }, primaryHeight: { 1117 })
    }

    /// Over the island the window takes clicks; over its transparent parts
    /// and anywhere else it lets them through.
    @Test func takesClicksOnlyOverTheIsland() {
        let window = FakeClickWindow()
        var p = CGPoint(x: 864, y: 1000)
        let t = tracker(window, pointer: { p }, shape: IslandShape(frame: island, layout: layout, screen: ScreenMetrics.notchedLaptop.frame))
        var hovers: [Bool] = []
        t.onHover = { hovers.append($0) }
        t.tick()
        #expect(!window.ignoresMouseEvents)
        p = CGPoint(x: 631, y: 919)  // blank corner of the panel, beside the rounded corner
        t.tick()
        #expect(window.ignoresMouseEvents)
        p = CGPoint(x: 200, y: 300)
        t.tick()
        #expect(window.ignoresMouseEvents)
        #expect(hovers == [true, false])
        t.stop()
    }

    @Test func publishesTheShapeForClickChecks() {
        let window = FakeClickWindow(number: 777_001)
        let t = tracker(window, pointer: { CGPoint(x: 10, y: 10) }, shape: IslandShape(frame: island, layout: layout, screen: ScreenMetrics.notchedLaptop.frame))
        t.tick()
        let snap = OwnWindows.snapshot()
        #expect(snap.clickThrough.contains(777_001))
        #expect(snap.takingClicks.contains(CGRect(x: 629, y: 0, width: 470, height: 200)))
        t.stop()
        #expect(!OwnWindows.snapshot().takingClicks.contains(CGRect(x: 629, y: 0, width: 470, height: 200)))
        OwnWindows.set(777_001, ignoresMouseEvents: false)
    }

    /// Fast only while the pointer is near the island or along the top of
    /// the screen: an idle island far from the pointer ticks at 10 Hz.
    @Test func ticksFastOnlyNearTheTop() {
        let window = FakeClickWindow()
        var p = CGPoint(x: 864, y: 400)
        let screen = ScreenMetrics.notchedLaptop.frame
        let t = tracker(window, pointer: { p }, shape: IslandShape(frame: island, layout: layout, screen: screen))
        #expect(t.tick() == PointerPolicy.slowInterval)
        p = CGPoint(x: 864, y: 850)  // within 120 pt of the island
        #expect(t.tick() == PointerPolicy.fastInterval)
        p = CGPoint(x: 1600, y: 1100)  // along the top, far to the side
        #expect(t.tick() == PointerPolicy.fastInterval)
        p = CGPoint(x: 1600, y: 600)
        #expect(t.tick() == PointerPolicy.slowInterval)
        #expect(PointerPolicy.slowInterval >= 0.1)
        let none = tracker(window, pointer: { p }, shape: nil)
        #expect(none.tick() == PointerPolicy.slowInterval)
        #expect(window.ignoresMouseEvents)
        t.stop()
    }
}

extension PointerTrackerTests {
    /// What an idle island costs: one look at the pointer, times the slow
    /// rate, must stay far below 1% of one core.
    @Test func idleTrackingIsCheap() {
        let window = FakeClickWindow()
        var x: CGFloat = 100
        let t = tracker(window, pointer: { CGPoint(x: x, y: 300) }, shape: IslandShape(frame: island, layout: layout, screen: ScreenMetrics.notchedLaptop.frame))
        let n = 5000
        let start = DispatchTime.now().uptimeNanoseconds
        for i in 0..<n {
            x = CGFloat(100 + i % 50)
            t.tick()
        }
        let perTick = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9 / Double(n)
        let share = perTick / PointerPolicy.slowInterval
        print("MEASURED island pointer tick \(String(format: "%.1f", perTick * 1e6)) µs, idle share of one core \(String(format: "%.4f", share * 100))%")
        #expect(share < 0.001)
        t.stop()
    }
}

@MainActor @Suite struct ConfirmShortcutTests {
    /// ⌘Return is registered only while a confirmation waits, fires once,
    /// and is gone again afterwards (so the app in front gets it back).
    @Test func registeredOnlyWhileAConfirmationWaits() {
        let keys = FakeHotKeys()
        let s = ConfirmShortcut(registrar: keys)
        #expect(keys.registered.isEmpty)
        var confirmed = 0
        #expect(s.arm { confirmed += 1 } == .registered)
        #expect(keys.registered.values.contains(ConfirmShortcut.shortcut))
        #expect(ConfirmShortcut.shortcut == Shortcut(keyCode: 36, modifiers: [.cmd]))
        keys.fire(ConfirmShortcut.shortcut, pressed: true)
        keys.fire(ConfirmShortcut.shortcut, pressed: true)
        #expect(confirmed == 1)
        #expect(keys.registered.isEmpty)
        #expect(!s.isArmed)
    }

    @Test func withdrawnConfirmationsRemoveIt() {
        let keys = FakeHotKeys()
        let s = ConfirmShortcut(registrar: keys)
        var confirmed = false
        s.arm { confirmed = true }
        s.disarm()
        #expect(keys.registered.isEmpty)
        keys.onEvent?(0x0C0F, true)
        #expect(!confirmed)
    }

    @Test func releaseDoesNotConfirm() {
        let keys = FakeHotKeys()
        let s = ConfirmShortcut(registrar: keys)
        var confirmed = false
        s.arm { confirmed = true }
        keys.fire(ConfirmShortcut.shortcut, pressed: false)
        #expect(!confirmed)
        #expect(s.isArmed)
    }

    @Test func aTakenShortcutLeavesTheButtons() {
        let keys = FakeHotKeys()
        keys.taken = [ConfirmShortcut.shortcut]
        let s = ConfirmShortcut(registrar: keys)
        #expect(s.arm {} == .taken)
        #expect(!s.isArmed)
    }

    /// Two users of one registrar each get only their own shortcuts.
    @Test func hubRoutesEachShortcutToItsOwner() {
        let keys = FakeHotKeys()
        let hub = HotKeyHub(base: keys)
        let other = hub.channel()
        var otherFired: [UInt32] = []
        other.onEvent = { id, _ in otherFired.append(id) }
        #expect(other.register(Shortcut(keyCode: 49, modifiers: [.control]), id: 1) == .registered)
        let s = ConfirmShortcut(registrar: hub.channel())
        var confirmed = 0
        s.arm { confirmed += 1 }
        keys.fire(ConfirmShortcut.shortcut, pressed: true)
        keys.fire(Shortcut(keyCode: 49, modifiers: [.control]), pressed: true)
        #expect(confirmed == 1)
        #expect(otherFired == [1])
        #expect(keys.registered.count == 1)  // ⌘Return went away after the answer
    }
}

@MainActor @Suite struct IslandPanelTests {
    /// The window itself, never shown: non-activating, above the menu bar,
    /// on every Space, passes clicks through until the tracker says
    /// otherwise, and cannot take the keyboard on its own.
    @Test func windowSettings() {
        _ = NSApplication.shared
        let panel = IslandPanel(frame: CGRect(x: 0, y: 0, width: 616, height: 718))
        defer { panel.close() }
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.styleMask.contains(.borderless))
        #expect(panel.level.rawValue == NSWindow.Level.statusBar.rawValue + 1)
        #expect(panel.collectionBehavior.contains(.canJoinAllSpaces))
        #expect(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        #expect(panel.collectionBehavior.contains(.stationary))
        #expect(panel.collectionBehavior.contains(.ignoresCycle))
        #expect(panel.ignoresMouseEvents)
        #expect(!panel.canBecomeKey)
        #expect(!panel.canBecomeMain)
        #expect(!panel.isOpaque)
        #expect(!panel.hidesOnDeactivate)
        #expect(panel.sharingType == .readOnly)
        #expect(!panel.isVisible)
        // Kept above the menu bar, never pushed down.
        let up = CGRect(x: 0, y: 5000, width: 10, height: 10)
        #expect(panel.constrainFrameRect(up, to: nil) == up)
    }
}
