import AppCore
import AppKit
import SwiftUI

/// History for the app: the stores in the data folder, the recorder that
/// hears every task's events, and the window. Follows the retention
/// setting as it changes; "Run again" starts the request through the
/// island like a typed request.
@MainActor
final class HistoryFeature {
    let store: HistoryStore
    let routines: RoutineStore
    let browser: HistoryBrowser
    private let recorder: HistoryRecorder
    private weak var model: AppModel?
    private let l10n: L10n
    private var window: HistoryWindowController?
    private var watch: Task<Void, Never>?

    init(settings: SettingsStore, model: AppModel, l10n: L10n, directory: DataDirectory = .standard()) {
        self.model = model
        self.l10n = l10n
        store = HistoryStore(directory: directory, retention: settings.current.historyRetention)
        routines = RoutineStore(directory: directory)
        store.load()
        routines.load()
        recorder = HistoryRecorder(store: store, appName: Self.appName)
        browser = HistoryBrowser(store: store, routines: routines)
        browser.start = { [weak model] rerun in
            // Another AI tool's request stays the tool's: every action asks.
            model?.start(rerun.text, mode: rerun.mode, origin: rerun.origin)
        }
        browser.busy = { [weak model] in model?.taskRunning ?? false }
        let store = store
        let changes = settings.changes()
        watch = Task { @MainActor [weak store] in
            for await s in changes { store?.setRetention(s.historyRetention) }
        }
    }

    /// Every engine event the island shows, with who started the task.
    func handle(_ event: EngineEvent) {
        recorder.handle(event) { [weak model] in
            guard let model else { return nil }
            return HistoryTaskInfo(
                request: model.requestText, mode: model.island.mode, origin: model.origin, model: model.modelName)
        }
    }

    /// Reads the stores again (after "Delete all local data").
    func reload() {
        store.load()
        routines.load()
    }

    func show() {
        let window = self.window ?? HistoryWindowController(browser: browser, l10n: l10n)
        self.window = window
        window.show()
    }

    /// The app's name for a bundle id, as Finder shows it.
    static func appName(_ bundleID: String) -> String? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let name = FileManager.default.displayName(atPath: url.path(percentEncoded: false))
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }
}

/// The History window: one instance, brought forward when opened again.
/// Opening it makes the app regular (Dock icon, ⌘Tab); closing it goes
/// back to accessory once no other window is open.
@MainActor
final class HistoryWindowController: NSObject, NSWindowDelegate {
    static let windowID = "history"

    private let browser: HistoryBrowser
    private let l10n: L10n
    private var window: NSWindow?

    init(browser: HistoryBrowser, l10n: L10n) {
        self.browser = browser
        self.l10n = l10n
    }

    func show() {
        browser.opened()
        let window = self.window ?? makeWindow()
        self.window = window
        updateTitle()
        DockPresence.shared.opened(Self.windowID)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindow() -> NSWindow {
        let size = ZyMetrics.historySize
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.minSize = CGSize(width: 860, height: 560)
        window.setFrameAutosaveName("HistoryWindow")
        window.contentView = NSHostingView(rootView: HistoryView(browser: browser).interfaceLanguage(l10n))
        if window.frame.size.width < 860 { window.setContentSize(size) }
        window.center()
        window.delegate = self
        return window
    }

    /// The window's title (Window menu, Mission Control) in the interface language.
    private func updateTitle() {
        guard let window else { return }
        withObservationTracking {
            window.title = l10n("history.window.title")
        } onChange: { [weak self] in
            Task { @MainActor in self?.updateTitle() }
        }
    }

    func windowWillClose(_ notification: Notification) {
        DockPresence.shared.closed(Self.windowID)
    }
}
