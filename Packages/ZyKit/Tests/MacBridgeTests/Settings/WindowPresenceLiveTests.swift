import AppCore
import AppKit
import TestSupport
import Testing

/// With a real window: the app becomes regular (Dock icon, ⌘Tab) while a
/// window of its own is open and goes back to accessory once it closes,
/// the way the settings window does it. Opens a window, so it runs only
/// with ZY_LIVE_TESTS=1.
@MainActor @Suite(.serialized) struct WindowPresenceLiveTests {
    @Test(.enabled(if: LiveTests.ready("WindowPresenceLiveTests.regularWhileAWindowIsOpen")))
    func regularWhileAWindowIsOpen() {
        let app = NSApplication.shared
        let before = app.activationPolicy()
        defer { app.setActivationPolicy(before) }
        app.setActivationPolicy(.accessory)

        var presence = WindowPresence()
        func apply(_ p: WindowPresence.Policy?) {
            guard let p else { return }
            app.setActivationPolicy(p == .regular ? .regular : .accessory)
        }
        let window = NSWindow(
            contentRect: CGRect(x: 200, y: 200, width: 320, height: 200), styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        apply(presence.opened("settings"))
        window.orderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        #expect(app.activationPolicy() == .regular)

        window.close()
        apply(presence.closed("settings"))
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        #expect(app.activationPolicy() == .accessory)
    }
}
