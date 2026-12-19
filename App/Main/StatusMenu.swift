import AppCore
import AppKit
import MacBridge
import Observation

/// The menu bar entry. Without a Dock icon it is the one fixed way in (and
/// out) of the app, also on external displays.
@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    private let item: NSStatusItem
    private let l10n: L10n
    private let model: AppModel
    private let openTextBox: () -> Void
    private let openHistory: () -> Void
    private let openSettings: () -> Void
    /// The version an update offers (nil: none) and how to show it (About).
    var update: (version: () -> UpdateVersion?, open: () -> Void)?

    init(
        l10n: L10n, model: AppModel, openTextBox: @escaping () -> Void, openHistory: @escaping () -> Void,
        openSettings: @escaping () -> Void
    ) {
        self.l10n = l10n
        self.model = model
        self.openTextBox = openTextBox
        self.openHistory = openHistory
        self.openSettings = openSettings
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        refresh()
    }

    /// Rebuilt every time it opens, so it shows the current language and
    /// offers Stop only while a task runs.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(entry(l10n("common.menu.talkOrType"), #selector(talkOrType)))
        if model.taskRunning {
            menu.addItem(entry(l10n("common.menu.stop"), #selector(stopTask)))
        }
        if model.liveActive || model.island.live?.stage.isOffer == true {
            menu.addItem(entry(l10n("common.menu.endLive"), #selector(toggleLive)))
            if model.liveActive {
                menu.addItem(
                    entry(l10n(model.liveMuted ? "common.menu.unmuteLive" : "common.menu.muteLive"), #selector(toggleMute)))
                menu.addItem(entry(l10n("common.menu.microphoneMode"), #selector(showMicrophoneModes)))
            }
        } else {
            menu.addItem(entry(l10n("common.menu.live"), model.taskRunning ? nil : #selector(toggleLive)))
        }
        menu.addItem(.separator())
        menu.addItem(entry(l10n("common.menu.history"), #selector(showHistory)))
        menu.addItem(entry(l10n("common.menu.settings"), #selector(showSettings), key: ","))
        if let version = update?.version() {
            menu.addItem(entry(l10n("common.menu.update", Brand.appName, version.description), #selector(showUpdate)))
        }
        menu.addItem(.separator())
        let quit = NSMenuItem(
            title: l10n("common.menu.quit", Brand.appName),
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)
    }

    private func entry(_ title: String, _ action: Selector?, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = action == nil ? nil : self
        item.isEnabled = action != nil
        return item
    }

    @objc private func talkOrType() { openTextBox() }

    @objc private func stopTask() { model.stop() }

    @objc private func toggleLive() { model.toggleLive() }

    @objc private func toggleMute() { model.setLiveMuted(!model.liveMuted) }

    /// The system's picker, where Voice Isolation keeps other voices out.
    @objc private func showMicrophoneModes() { MicrophoneModes.showPicker() }

    @objc private func showHistory() { openHistory() }

    @objc private func showSettings() { openSettings() }

    @objc private func showUpdate() { update?.open() }

    /// Shows or hides the menu bar entry ("Show in menu bar" in General).
    func setVisible(_ visible: Bool) {
        item.isVisible = visible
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
