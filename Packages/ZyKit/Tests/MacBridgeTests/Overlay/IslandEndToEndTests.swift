import AppCore
import AppKit
import ApplicationServices
import Carbon
import Foundation
import TestSupport
import Testing

@testable import MacBridge

/// The island's window with the real window server, against a fixture
/// window this test opens (never another app): clicks on its transparent
/// parts reach the fixture, a click on its button leaves the fixture in
/// front, and ⌘Return while a confirmation waits goes to the island, not to
/// the fixture. They open windows, move the pointer and post real clicks
/// and keys, so they run only with `ZY_LIVE_TESTS=1`
/// (`ZY_LIVE_TESTS=1 scripts/e2e.sh --filter IslandEndToEndTests`). The app in
/// front and the pointer are put back afterwards.
@MainActor @Suite(.serialized, .liveExclusive) struct IslandEndToEndTests {
    nonisolated static let available: Bool = {
        guard LiveTests.ready("IslandEndToEndTests") else { return false }
        let ok = AXIsProcessTrusted() && CGPreflightPostEventAccess()
        if !ok { printSkipped("IslandEndToEndTests", reason: "Accessibility permission is missing for the test process") }
        return ok
    }()

    /// The fixture's content, Quartz global points: bottom right of the main display.
    nonisolated static var fixtureRect: CGRect {
        let d = CGDisplayBounds(CGMainDisplayID())
        return CGRect(x: d.maxX - 520, y: d.maxY - 420, width: 480, height: 340)
    }

    struct UserState {
        let front = NSWorkspace.shared.frontmostApplication
        let pointer = CGEvent(source: nil)?.location ?? .zero

        func restore() {
            CGWarpMouseCursorPosition(pointer)
            _ = front?.activate()
        }
    }

    /// An island panel over the top half of the fixture: an opaque "island"
    /// strip with one button, the rest transparent. Above the fixture's own
    /// (screen saver level) window for the test only.
    @MainActor final class Rig: NSObject {
        let panel: IslandPanel
        let tracker: PointerTracker
        let button: NSButton
        var pressed = 0
        let islandLocal: CGRect
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0

        init(over quartz: CGRect) {
            let cocoa = CGRect(x: quartz.minX, y: primaryHeight - quartz.maxY, width: quartz.width, height: quartz.height)
            panel = IslandPanel(frame: cocoa)
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 5)
            let content = NSView(frame: CGRect(origin: .zero, size: cocoa.size))
            // The island: the top 120 pt, full width (y-up inside the view).
            islandLocal = CGRect(x: 0, y: 0, width: cocoa.width, height: 120)
            let strip = NSView(frame: CGRect(x: 0, y: cocoa.height - 120, width: cocoa.width, height: 120))
            strip.wantsLayer = true
            strip.layer?.backgroundColor = NSColor.black.cgColor
            content.addSubview(strip)
            button = NSButton(frame: CGRect(x: 20, y: 30, width: 160, height: 44))
            strip.addSubview(button)
            panel.contentView = content
            let frameNow = cocoa
            let layout = IslandLayout(
                style: .notch, notchWidth: 0, notchHeight: 32, topInset: 0, panelSize: cocoa.size, maxHeight: cocoa.height)
            let island = CGRect(x: cocoa.minX, y: cocoa.maxY - 120, width: cocoa.width, height: 120)
            tracker = PointerTracker(
                window: panel, shape: { IslandShape(frame: island, layout: layout, screen: frameNow) })
            super.init()
            button.target = self
            button.action = #selector(press)
        }

        /// Presses that count as the user's, by the island's own check.
        var accepted = 0

        @objc func press() {
            pressed += 1
            if ConfirmAnswerFilter().acceptsClick(NSApp.currentEvent?.cgEvent) { accepted += 1 }
        }

        func show() {
            panel.orderFrontRegardless()
            tracker.tick()
        }

        func close() {
            tracker.stop()
            panel.orderOut(nil)
            panel.close()
        }
    }

    func move(to p: CGPoint) {
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?
            .post(tap: .cghidEventTap)
    }

    func click(_ p: CGPoint) {
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)?
                .post(tap: .cghidEventTap)
            usleep(30_000)
        }
    }

    /// ⌘Return as a keyboard sends it: Command goes down, Return is
    /// pressed, Command comes up. (Return with only the Command flag set
    /// leaves Command held down in the system's key state afterwards, so
    /// every later click is a ⌘-click.)
    func cmdReturn() {
        func post(_ key: CGKeyCode, down: Bool, flags: CGEventFlags, modifier: Bool = false) {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down)
            if modifier { e?.type = .flagsChanged }
            e?.flags = flags
            e?.post(tap: .cghidEventTap)
            usleep(10_000)
        }
        post(55, down: true, flags: .maskCommand, modifier: true)
        post(36, down: true, flags: .maskCommand)
        post(36, down: false, flags: .maskCommand)
        post(55, down: false, flags: [], modifier: true)
    }

    /// A click as this app's input path posts it: tagged.
    func ownClick(_ p: CGPoint) {
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)
            e?.setIntegerValueField(.eventSourceUserData, value: InputEventTag.userData)
            e?.post(tap: .cghidEventTap)
            usleep(30_000)
        }
    }

    /// Polls `check` for up to `seconds` of real time (the fixture is a real process).
    func waitUntil(_ seconds: Double = 2, _ check: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if check() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return check()
    }

    /// AppKit in this process, and the main run loop kept running while it
    /// handles events (see `MainRunLoopKeeper`).
    static func startAppKit() {
        _ = NSApplication.shared
        MainRunLoopKeeper.install()
    }

    /// Lets this process handle the events the window server sent it.
    func pump(_ seconds: Double = 0.4) async {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            while let e = NSApp.nextEvent(matching: .any, until: Date(), inMode: .default, dequeue: true) {
                NSApp.sendEvent(e)
            }
            _ = RunCurrentEventLoop(0.01)
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    /// Launches the fixture and brings it to the front by clicking it, as
    /// a user would. Returns nil (and the test records why) if it did not.
    func frontFixture() async throws -> TakeoverFixtureApp? {
        let fx = try await TakeoverFixtureApp.launch(Self.fixtureRect)
        click(CGPoint(x: fx.rect.midX, y: fx.rect.maxY - 30))
        let front = await waitUntil(3) { NSWorkspace.shared.frontmostApplication?.processIdentifier == fx.pid }
        #expect(front, "the fixture did not come to the front")
        return front ? fx : nil
    }

    @Test(.enabled(if: IslandEndToEndTests.available))
    func clicksOnTheBlankPartReachTheAppBelow() async throws {
        Self.startAppKit()
        let user = UserState()
        defer { user.restore() }
        let fx = try await TakeoverFixtureApp.launch(Self.fixtureRect)
        defer { fx.terminate() }
        let rig = Rig(over: fx.rect)
        defer { rig.close() }
        rig.show()

        // Below the island strip: transparent, so the fixture gets the click.
        let blank = CGPoint(x: fx.rect.midX, y: fx.rect.maxY - 40)
        move(to: blank)
        usleep(50_000)
        rig.tracker.tick()
        #expect(rig.panel.ignoresMouseEvents)
        click(blank)
        #expect(await waitUntil { !fx.events("down").isEmpty })

        // On the island strip: the island takes it, the fixture sees nothing.
        let downs = fx.events("down").count
        let onIsland = CGPoint(x: fx.rect.maxX - 40, y: fx.rect.minY + 60)
        move(to: onIsland)
        usleep(50_000)
        rig.tracker.tick()
        #expect(!rig.panel.ignoresMouseEvents)
        // The window server learns the change when the run loop turns, as it
        // does in the app between the pointer arriving and the click.
        await pump(0.1)
        click(onIsland)
        await pump()
        #expect(fx.events("down").count == downs)
    }

    @Test(.enabled(if: IslandEndToEndTests.available))
    func clickingTheConfirmButtonKeepsTheFrontApp() async throws {
        Self.startAppKit()
        let user = UserState()
        defer { user.restore() }
        guard let fx = try await frontFixture() else { return }
        defer { fx.terminate() }
        let rig = Rig(over: fx.rect)
        defer { rig.close() }
        rig.show()

        // The button: 20...180 x, 30...74 y from the strip's bottom (y-up).
        let buttonCenter = CGPoint(x: fx.rect.minX + 100, y: fx.rect.minY + 120 - 52)
        move(to: buttonCenter)
        usleep(50_000)
        rig.tracker.tick()
        await pump(0.1)
        click(buttonCenter)
        await pump()
        #expect(rig.pressed == 1)
        #expect(NSWorkspace.shared.frontmostApplication?.processIdentifier == fx.pid)
        #expect(!NSApp.isActive)
    }

    @Test(.enabled(if: IslandEndToEndTests.available))
    func commandReturnGoesToTheIslandNotTheFrontApp() async throws {
        Self.startAppKit()
        let user = UserState()
        defer { user.restore() }
        guard let fx = try await frontFixture() else { return }
        defer { fx.terminate() }
        let keys = CarbonHotKeys()
        defer { keys.unregisterAll() }
        // The hub must outlive the shortcut: its channel holds it weakly.
        let hub = HotKeyHub(base: keys)
        defer { withExtendedLifetime(hub) {} }
        let shortcut = ConfirmShortcut(registrar: hub.channel())
        var confirmed = 0
        #expect(shortcut.arm { confirmed += 1 } == .registered)

        cmdReturn()
        await pump(0.6)
        #expect(confirmed == 1)
        let returns = { fx.events("key").filter { ($0["chars"] as? String) == "\r" } }
        #expect(returns().isEmpty, "⌘Return reached the app in front")
        #expect(NSWorkspace.shared.frontmostApplication?.processIdentifier == fx.pid)

        // Answered: the shortcut is gone and ⌘Return reaches the app again.
        #expect(!shortcut.isArmed)
        cmdReturn()
        #expect(await waitUntil { !returns().isEmpty })
        #expect(confirmed == 1)
    }

    /// The app's own click on the confirm button, and ⌘Return while the
    /// app's input path is acting, never answer; the user's own do.
    @Test(.enabled(if: IslandEndToEndTests.available))
    func theAppsOwnClickOrKeyNeverAnswersAConfirmation() async throws {
        Self.startAppKit()
        let user = UserState()
        defer { user.restore() }
        guard let fx = try await frontFixture() else { return }
        defer { fx.terminate() }
        let rig = Rig(over: fx.rect)
        defer { rig.close() }
        rig.show()
        let buttonCenter = CGPoint(x: fx.rect.minX + 100, y: fx.rect.minY + 120 - 52)
        move(to: buttonCenter)
        usleep(50_000)
        rig.tracker.tick()
        await pump(0.1)
        ownClick(buttonCenter)
        await pump()
        #expect(rig.accepted == 0, "a tagged click does not answer (it reached the button \(rig.pressed) times)")
        click(buttonCenter)
        await pump()
        #expect(rig.accepted == 1, "the user's own click does")

        let keys = CarbonHotKeys()
        defer { keys.unregisterAll() }
        // The hub must outlive the shortcut: its channel holds it weakly.
        let hub = HotKeyHub(base: keys)
        defer { withExtendedLifetime(hub) {} }
        let shortcut = ConfirmShortcut(registrar: hub.channel())
        let filter = ConfirmAnswerFilter()
        var answered = 0
        var refused = 0
        #expect(shortcut.arm { if filter.acceptsShortcut() { answered += 1 } else { refused += 1 } } == .registered)
        InjectedInput.shared.begin()
        cmdReturn()
        await pump(0.6)
        InjectedInput.shared.end()
        #expect(answered == 0, "⌘Return while the input path acts does not answer")
        #expect(refused == 1)
    }

    @Test(.enabled(if: IslandEndToEndTests.available))
    func theTextBoxGivesTheKeyboardBack() async throws {
        Self.startAppKit()
        let user = UserState()
        defer { user.restore() }
        guard let fx = try await frontFixture() else { return }
        defer { fx.terminate() }
        let rig = Rig(over: fx.rect)
        defer { rig.close() }
        rig.show()
        rig.panel.lendKeyboard()
        await pump(0.2)
        #expect(rig.panel.isKeyWindow)
        #expect(NSWorkspace.shared.frontmostApplication?.processIdentifier == fx.pid)
        rig.panel.returnKeyboard()
        await pump(0.3)
        #expect(!rig.panel.isKeyWindow)
        #expect(NSWorkspace.shared.frontmostApplication?.processIdentifier == fx.pid)
    }
}
