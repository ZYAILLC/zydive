import AppKit

/// Starts the app as an accessory: no Dock icon and no window, only the menu
/// bar entry. Windows such as Settings and History switch the policy to
/// `.regular` while open and back to `.accessory` when the last one closes.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusMenu: StatusMenu?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        statusMenu = StatusMenu(l10n: .shared)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
