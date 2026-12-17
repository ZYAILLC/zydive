import AppKit

// Test app that automated tests capture and drive instead of the user's own
// apps. It starts as an ordinary app with no windows yet; the test windows
// are added together with the test tools.

let app = NSApplication.shared
app.setActivationPolicy(.regular)
app.run()
