import AppCore
import AppKit
import Testing

@testable import MacBridge

/// The drawing panel's window settings, checked on a panel that is created
/// but never shown: it never takes the mouse or the keyboard, never
/// activates the app, sits between normal windows and the island, and is on
/// every Space, full-screen ones included.
@MainActor @Suite struct DrawPanelTests {
    func panel(_ d: DisplayGeometry = FakeDisplays.left) -> DrawPanel {
        _ = NSApplication.shared
        return DrawPanel(display: d, mainHeight: 982, scene: { nil })
    }

    @Test func neverTakesTheMouseWhateverIsSet() {
        let p = panel()
        defer { p.orderOut(nil) }
        #expect(p.ignoresMouseEvents)
        p.ignoresMouseEvents = false
        #expect(p.ignoresMouseEvents)
        #expect(!p.acceptsMouseMovedEvents)
        // The drawing view is never a hit-test target and takes no first click.
        let view = try? #require(p.contentView as? DrawCanvasView)
        #expect(view?.hitTest(NSPoint(x: 10, y: 10)) == nil)
        #expect(view?.acceptsFirstMouse(for: nil) == false)
        #expect(view?.isAccessibilityElement() == false)
    }

    @Test func neverTakesFocusOrActivatesTheApp() {
        let p = panel()
        #expect(p.styleMask.contains(.nonactivatingPanel))
        #expect(p.styleMask.contains(.borderless))
        #expect(!p.canBecomeKey)
        #expect(!p.canBecomeMain)
        #expect(p.becomesKeyOnlyIfNeeded)
        #expect(!p.hidesOnDeactivate)
        #expect(p.isExcludedFromWindowsMenu)
        #expect(!p.isVisible)
    }

    @Test func sitsAboveWindowsAndUnderTheIslandOnEverySpace() {
        let p = panel()
        #expect(p.level.rawValue > NSWindow.Level.normal.rawValue)
        #expect(p.level.rawValue > NSWindow.Level.floating.rawValue)
        #expect(p.level.rawValue < IslandPanel.islandLevel.rawValue)
        #expect(p.collectionBehavior.contains(.canJoinAllSpaces))
        #expect(p.collectionBehavior.contains(.fullScreenAuxiliary))
        #expect(p.collectionBehavior.contains(.stationary))
        #expect(p.collectionBehavior.contains(.ignoresCycle))
        #expect(!p.isOpaque)
        #expect(p.backgroundColor == .clear)
        #expect(!p.hasShadow)
        // The user's screenshots still show it; frames for models leave it
        // out by window number.
        #expect(p.sharingType == .readOnly)
    }

    @Test func coversItsWholeDisplay() {
        let left = panel(FakeDisplays.left)
        #expect(left.frame == CGRect(x: -1920, y: 0, width: 1920, height: 1080))
        let above = panel(FakeDisplays.above)
        #expect(above.frame == CGRect(x: 200, y: 982, width: 2560, height: 1440))
        #expect(above.contentView?.frame.size == CGSize(width: 2560, height: 1440))
        #expect((above.contentView as? DrawCanvasView)?.isFlipped == true)
        // A frame AppKit would push under the menu bar stays put.
        let r = CGRect(x: 0, y: 900, width: 100, height: 200)
        #expect(above.constrainFrameRect(r, to: nil) == r)
    }

    @Test func liveMakerBuildsPanels() {
        _ = NSApplication.shared
        let s = PanelSurfaceMaker().make(for: FakeDisplays.main, mainHeight: 982, scene: { nil })
        let p = s as? DrawPanel
        #expect(p != nil)
        #expect(p?.ignoresMouseEvents == true)
        #expect(s.display == FakeDisplays.main)
    }
}
