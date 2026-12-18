import AppCore
import AppKit
import MacBridge

/// Starts the app as an accessory: no Dock icon, the menu bar entry and the
/// floating island. Windows such as Settings and History switch the policy
/// to `.regular` while open and back to `.accessory` when the last one closes.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusMenu: StatusMenu?
    private var island: IslandController?
    /// One registrar for every global shortcut of the app; each user gets
    /// its own channel (Carbon hands each hot key to a single handler).
    private let hotKeys = HotKeyHub(base: CarbonHotKeys())
    let model = AppModel(l10n: .shared)

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let island = IslandController(model: model, hotKeys: hotKeys.channel())
        island.start()
        self.island = island
        statusMenu = StatusMenu(l10n: .shared, model: model, openTextBox: { [weak island] in island?.takeKeyboard() })
    }

    func applicationWillTerminate(_ notification: Notification) {
        island?.stop()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
