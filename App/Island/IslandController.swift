// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import AppKit
import MacBridge
import Observation
import SwiftUI

/// Hosting view that takes the first click, so a button on the island works
/// without making this app active first.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Owns the island's window: where it is, when it takes clicks and the
/// keyboard, the ⌘Return shortcut while a confirmation waits, VoiceOver
/// announcements, and the system's motion and contrast settings.
@MainActor
final class IslandController {
    let model: AppModel
    let stage: IslandStage
    let panel: IslandPanel
    /// Keep the island on the main screen instead of the pointer's.
    var alwaysMainScreen = false {
        didSet { if started, alwaysMainScreen != oldValue { place() } }
    }

    private let host: FirstClickHostingView<IslandRootView>
    private var tracker: PointerTracker?
    private let confirmShortcut: ConfirmShortcut
    private var armedFor: UUID?
    private(set) var screen: ScreenMetrics
    private var tickCount = 0
    private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []
    private var started = false

    init(model: AppModel, hotKeys: any HotKeyRegistering) {
        self.model = model
        let s = Self.pickScreen(keeping: nil, mainOnly: false)
        screen = s
        let layout = IslandPlacement.layout(for: s)
        stage = IslandStage(layout: layout)
        panel = IslandPanel(frame: IslandPlacement.panelFrame(s, layout))
        confirmShortcut = ConfirmShortcut(registrar: hotKeys)
        host = FirstClickHostingView(rootView: IslandRootView(model: model, stage: stage))
        host.sizingOptions = []
        host.frame = CGRect(origin: .zero, size: layout.panelSize)
        panel.contentView = host
        panel.onMouseDown = { [weak self] point in self?.mouseDown(at: point) }
        model.announce = { [weak self] a in self?.announce(a) }
    }

    // MARK: - Lifecycle

    func start() {
        guard !started else { return }
        started = true
        updateDisplayOptions()
        place()
        panel.orderFrontRegardless()
        let t = PointerTracker(window: panel, shape: { [weak self] in self?.shape })
        t.onHover = { [weak self] inside in self?.model.pointer(inside: inside) }
        t.onTick = { [weak self] in self?.tick() }
        t.start()
        tracker = t
        observeModel()
        let nc = NotificationCenter.default
        observers.append(
            (nc, nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.place() }
            }))
        let ws = NSWorkspace.shared.notificationCenter
        observers.append(
            (ws, ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.place() }
            }))
        observers.append(
            (ws, ws.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateDisplayOptions() }
            }))
    }

    func stop() {
        tracker?.stop()
        tracker = nil
        confirmShortcut.disarm()
        for o in observers { o.center.removeObserver(o.token) }
        observers.removeAll()
        panel.orderOut(nil)
        started = false
    }

    // MARK: - Keyboard

    /// "Talk or type" (menu bar, ⇧⌘Space): open the text box and give it
    /// the keyboard. In any other state the island takes the keyboard so
    /// Tab and Space reach its buttons.
    func takeKeyboard() {
        if model.island.phase == .idle || model.island.phase == .done || model.island.phase == .failed
            || model.island.phase == .unverified
        {
            model.openTextBox()
        }
        panel.lendKeyboard()
        stage.focusRequest += 1
    }

    /// A click in a text field takes the keyboard (and only then).
    private func mouseDown(at windowPoint: CGPoint) {
        let local = CGPoint(x: windowPoint.x, y: panel.frame.height - windowPoint.y)
        guard stage.fieldRects.values.contains(where: { $0.contains(local) }) else { return }
        if !panel.keyAllowed { panel.lendKeyboard() }
        stage.focusRequest += 1
    }

    // MARK: - Reacting to the model

    private func observeModel() {
        withObservationTracking {
            _ = model.island.phase
            _ = model.island.confirm?.id
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.started else { return }
                self.react()
                self.observeModel()
            }
        }
        react()
    }

    private func react() {
        let phase = model.island.phase
        // The keyboard goes back as soon as no text field shows.
        if panel.keyAllowed, phase != .input, phase != .question { panel.returnKeyboard() }
        // ⌘Return only while a confirmation waits.
        let pending = model.island.confirm?.id
        if pending != armedFor {
            confirmShortcut.disarm()
            armedFor = nil
            if pending != nil, confirmShortcut.arm({ [weak self] in self?.model.answerConfirm(allow: true) }) == .registered {
                armedFor = pending
            }
        }
        if !phase.holdsScreen { place() }
    }

    private func tick() {
        model.tick()
        tickCount += 1
        // Follow the pointer to another screen while no task runs.
        if tickCount % 10 == 0, !model.island.phase.holdsScreen, !alwaysMainScreen {
            let target = Self.pickScreen(keeping: nil, mainOnly: false)
            if target.displayID != screen.displayID { place() }
        }
    }

    // MARK: - Placement

    static func pickScreen(keeping id: UInt32?, mainOnly: Bool) -> ScreenMetrics {
        let all = NSScreen.screens.map(ScreenMetrics.init)
        if let id, let s = all.first(where: { $0.displayID == id }) { return s }
        if !mainOnly {
            let p = NSEvent.mouseLocation
            if let s = all.first(where: { $0.frame.insetBy(dx: 0, dy: -1).contains(p) }) { return s }
        }
        return NSScreen.screens.first.map(ScreenMetrics.init) ?? all.first ?? .external
    }

    /// Picks the screen, layout and panel frame. A running task stays on its screen.
    private func place() {
        let keep = model.island.phase.holdsScreen ? screen.displayID : nil
        let s = Self.pickScreen(keeping: keep, mainOnly: alwaysMainScreen)
        let layout = IslandPlacement.layout(for: s)
        let frame = IslandPlacement.panelFrame(s, layout)
        screen = s
        if stage.layout != layout { stage.layout = layout }
        if panel.frame != frame {
            host.frame = CGRect(origin: .zero, size: layout.panelSize)
            panel.setFrame(frame, display: true)
        }
        if started, !panel.isVisible { panel.orderFrontRegardless() }
    }

    /// The island's visible shape, global Cocoa coordinates.
    private var shape: IslandShape? {
        let local = stage.islandRect
        guard !local.isNull, !local.isEmpty else { return nil }
        return IslandShape(
            frame: IslandPlacement.islandFrame(panel: panel.frame, local: local), layout: stage.layout,
            screen: screen.frame)
    }

    // MARK: - Accessibility

    private func updateDisplayOptions() {
        let ws = NSWorkspace.shared
        model.reduceMotion = ws.accessibilityDisplayShouldReduceMotion
        model.increaseContrast = ws.accessibilityDisplayShouldIncreaseContrast
    }

    private func announce(_ a: IslandAnnouncement) {
        let text = IslandText.string(a.text, model.l10n)
        guard !text.isEmpty else { return }
        NSAccessibility.post(
            element: panel, notification: .announcementRequested,
            userInfo: [
                .announcement: text,
                .priority: (a.high ? NSAccessibilityPriorityLevel.high : .medium).rawValue,
            ])
    }
}
