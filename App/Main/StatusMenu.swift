import AppCore
import AppKit
import Observation

/// The menu bar entry. Without a Dock icon it is the one fixed way in (and
/// out) of the app, also on external displays.
@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    private let item: NSStatusItem
    private let l10n: L10n

    init(l10n: L10n) {
        self.l10n = l10n
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        refresh()
    }

    /// Rebuilt every time it opens, so it always shows the current language.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let quit = NSMenuItem(
            title: l10n("common.menu.quit", Brand.appName),
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)
    }

    /// Updates the button's description now and again whenever the language changes.
    private func refresh() {
        withObservationTracking {
            let description = l10n("common.statusItem.description", Brand.appName)
            item.button?.image =
                MenuBarImage.make(accessibilityDescription: description)
                ?? NSImage(systemSymbolName: "cursorarrow.rays", accessibilityDescription: description)
            item.button?.toolTip = description
        } onChange: { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
    }
}
