import AppCore
import AppKit
import SwiftUI

/// Switches the app between accessory (no Dock icon) and regular while one
/// of its windows is open. The rule is `WindowPresence` (AppCore, tested).
@MainActor
final class DockPresence {
    static let shared = DockPresence()
    private var presence = WindowPresence()

    func opened(_ window: String) {
        if let policy = presence.opened(window) { apply(policy) }
    }

    func closed(_ window: String) {
        if let policy = presence.closed(window) { apply(policy) }
    }

    private func apply(_ policy: WindowPresence.Policy) {
        NSApp.setActivationPolicy(policy == .regular ? .regular : .accessory)
    }
}

/// The settings window: one instance, brought forward when opened again.
/// Opening it makes the app regular (Dock icon, ⌘Tab) and active; closing
/// it goes back to accessory.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let windowID = "settings"

    private let makeServices: () -> SettingsServices
    private var services: SettingsServices?
    private var window: NSWindow?

    init(makeServices: @escaping () -> SettingsServices) {
        self.makeServices = makeServices
    }

    var isOpen: Bool { window?.isVisible ?? false }

    func show(page: SettingsPage? = nil) {
        let services = self.services ?? makeServices()
        self.services = services
        if let page { services.settings.page = page }
        services.settings.refresh()
        services.personal.refresh()
        let window = self.window ?? makeWindow(services)
        self.window = window
        updateTitle()
        DockPresence.shared.opened(Self.windowID)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindow(_ services: SettingsServices) -> NSWindow {
        let size = ZyMetrics.settingsMinimumSize
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.minSize = size
        window.setFrameAutosaveName("SettingsWindow")
        window.contentView = NSHostingView(
            rootView: SettingsRootView(services: services).interfaceLanguage(services.l10n))
        if window.frame.size.width < size.width { window.setContentSize(size) }
        window.center()
        window.delegate = self
        return window
    }

    /// The window's title (Window menu, Mission Control) in the interface language.
    private func updateTitle() {
        guard let services, let window else { return }
        withObservationTracking {
            window.title = services.l10n("settings.window.title", Brand.appName)
        } onChange: { [weak self] in
            Task { @MainActor in self?.updateTitle() }
        }
    }

    func windowWillClose(_ notification: Notification) {
        DockPresence.shared.closed(Self.windowID)
    }
}
