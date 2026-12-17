// Portions derived from Freefall (MIT). See NOTICE.
import AppKit
import SwiftUI

/// Transparent, borderless, non-activating panel above the menu bar. Fixed at
/// the largest island size; clicks pass through except over the island shape
/// (`IslandController.tick` turns mouse events on only while the pointer is
/// over it). Becomes key only after the text field is clicked.
final class IslandPanel: NSPanel {
    /// Set when the text field is clicked; cleared when the island collapses.
    var keyAllowed = false
    /// Text field frame in window coordinates (bottom-left origin).
    var fieldRectInWindow: CGRect = .null
    var onFieldClick: (() -> Void)?

    /// Above the menu bar and status items, below pop-up menus and alerts.
    static let islandLevel = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)

    init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = Self.islandLevel
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isMovable = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        setFrame(frame, display: false)
    }

    override var ignoresMouseEvents: Bool {
        didSet { OwnWindows.set(windowNumber, ignoresMouseEvents: ignoresMouseEvents) }
    }
    override var canBecomeKey: Bool { keyAllowed }
    override var canBecomeMain: Bool { false }

    /// The island sits over the menu bar; do not let AppKit push it down.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, !fieldRectInWindow.isNull, fieldRectInWindow.contains(event.locationInWindow) {
            onFieldClick?()
        }
        super.sendEvent(event)
    }
}

/// Owns the panel: placement, pointer pass-through, keyboard hand-back,
/// screen and Space changes, and the debug command channel.
@MainActor
final class IslandController: NSObject {
    static let commandName = Notification.Name("ai.z-y.zydive.island-spike.command")

    let model: IslandModel
    let panel: IslandPanel
    private(set) var screen: ScreenMetrics
    private let reduceMotionOverride: Bool?
    private var timer: Timer?
    private var cycleTimer: Timer?
    private var autoConfirm: Timer?
    private var tickCount = 0
    private var previousApp: NSRunningApplication?
    /// Block-based observers with the center each was added to, so `stop()` can remove them.
    private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []

    init(copy: Copy, reduceMotion: Bool?, sharingNone: Bool) {
        let s = Self.pickScreen(keeping: nil)
        screen = s
        let layout = Placement.layout(for: s)
        model = IslandModel(layout: layout, copy: copy)
        panel = IslandPanel(frame: Placement.panelFrame(s, layout))
        reduceMotionOverride = reduceMotion
        super.init()
        panel.sharingType = sharingNone ? .none : .readOnly
        let host = FirstClickHostingView(rootView: IslandRootView(model: model))
        host.sizingOptions = []
        host.frame = CGRect(origin: .zero, size: layout.panelSize)
        panel.contentView = host
        model.onGo = { [weak self] s in self?.go(s, source: "island") }
        model.onFocusField = { [weak self] in self?.focusField() }
        panel.onFieldClick = { [weak self] in self?.focusField() }
        updateReduceMotion()
    }

    // MARK: Lifecycle

    func start() {
        place("start")
        panel.orderFrontRegardless()
        OwnWindows.set(panel.windowNumber, ignoresMouseEvents: panel.ignoresMouseEvents)
        OwnWindows.setExcluded([UInt32(panel.windowNumber)])
        timer?.invalidate()
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t

        removeObservers()
        let nc = NotificationCenter.default
        observers.append((nc, nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.place("screen-parameters") }
        }))
        let ws = NSWorkspace.shared.notificationCenter
        observers.append((ws, ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.place("active-space") }
        }))
        observers.append((ws, ws.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateReduceMotion() }
        }))
        // Distributed notifications are suspended while an app is inactive,
        // and this app is never active, so ask for immediate delivery.
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(onCommand(_:)), name: Self.commandName,
                                                            object: nil, suspensionBehavior: .deliverImmediately)
        Log.line("started", dump())
    }

    /// Undoes `start()` and `startCycle(every:)`: invalidates every timer,
    /// removes every observer and hides the panel. Safe to call more than once.
    func stop() {
        timer?.invalidate()
        timer = nil
        cycleTimer?.invalidate()
        cycleTimer = nil
        autoConfirm?.invalidate()
        autoConfirm = nil
        removeObservers()
        DistributedNotificationCenter.default().removeObserver(self, name: Self.commandName, object: nil)
        panel.orderOut(nil)
        Log.line("stopped", ["pid": Int(getpid())])
    }

    private func removeObservers() {
        for o in observers { o.center.removeObserver(o.token) }
        observers.removeAll()
    }

    /// Cycle idle → listening → acting → confirm every `interval` seconds.
    func startCycle(every interval: TimeInterval) {
        cycleTimer?.invalidate()
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.next() } }
        RunLoop.main.add(t, forMode: .common)
        cycleTimer = t
    }

    func next() {
        let i = IslandState.cycle.firstIndex(of: model.state) ?? -1
        go(IslandState.cycle[(i + 1) % IslandState.cycle.count], source: "cycle")
    }

    private func updateReduceMotion() {
        model.reduceMotion = reduceMotionOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        Log.line("reduce-motion", ["on": model.reduceMotion])
    }

    // MARK: Screens

    static func screenMetrics() -> [ScreenMetrics] { NSScreen.screens.map(ScreenMetrics.init) }

    /// The screen under the pointer, unless `keeping` (a display id) is
    /// still attached.
    static func pickScreen(keeping id: UInt32?) -> ScreenMetrics {
        let all = screenMetrics()
        if let id, let s = all.first(where: { $0.displayID == id }) { return s }
        let p = NSEvent.mouseLocation
        if let s = all.first(where: { $0.frame.insetBy(dx: 0, dy: -1).contains(p) }) { return s }
        return (NSScreen.main.map(ScreenMetrics.init)) ?? all.first ?? LayoutDefaults.fallback
    }

    /// Recompute screen, layout and panel frame. A running task stays on its screen.
    func place(_ reason: String) {
        let s = Self.pickScreen(keeping: model.state.isTask ? screen.displayID : nil)
        let layout = Placement.layout(for: s)
        let frame = Placement.panelFrame(s, layout)
        screen = s
        if model.layout != layout { model.layout = layout }
        if panel.frame != frame {
            panel.contentView?.frame = CGRect(origin: .zero, size: layout.panelSize)
            panel.setFrame(frame, display: true)
        }
        if !panel.isVisible { panel.orderFrontRegardless() }
        var info = dump()
        info["reason"] = reason
        info["fullScreenLikely"] = Self.fullScreenLikely(on: s)
        Log.line("placed", info)
    }

    /// Metadata-only guess whether a full-screen app owns this display's
    /// active Space: the frontmost app has an on-screen layer-0 window as wide
    /// as the display that reaches its bottom edge and starts within the
    /// menu-bar/notch strip at the top (full-screen windows sit below the notch).
    static func fullScreenLikely(on s: ScreenMetrics) -> Bool {
        let primaryH = NSScreen.screens.first?.frame.height ?? s.frame.height
        let q = Placement.quartz(s.frame, primaryHeight: primaryH)
        guard let front = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        let strip = max(s.safeAreaTop, 40)
        return list.contains { w in
            guard (w[kCGWindowLayer as String] as? Int) == 0, (w[kCGWindowOwnerPID as String] as? Int) == Int(front),
                  let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b) else { return false }
            return abs(r.minX - q.minX) < 1 && abs(r.width - q.width) < 1 && abs(r.maxY - q.maxY) < 1
                && r.minY >= q.minY - 0.5 && r.minY <= q.minY + strip + 1
        }
    }

    // MARK: States

    func go(_ s: IslandState, source: String) {
        autoConfirm?.invalidate()
        autoConfirm = nil
        if model.state == .input && s != .input { releaseKeyboard() }
        let changed = model.state != s
        model.state = s
        model.stateStart = Date()
        if s == .acting && source == "island" {
            // As in the design: the demo task reaches the confirm step on its own.
            let t = Timer(timeInterval: 2.4, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.go(.confirm, source: "auto") }
            }
            RunLoop.main.add(t, forMode: .common)
            autoConfirm = t
        }
        if changed {
            NSAccessibility.post(element: panel, notification: .announcementRequested, userInfo: [
                .announcement: model.copy.stateName(s),
                .priority: (s == .confirm ? NSAccessibilityPriorityLevel.high : .medium).rawValue,
            ])
        }
        if !s.isTask { place("state-\(s.rawValue)") }
        Log.line("state", ["state": s.rawValue, "source": source])
    }

    /// The text field was clicked (or a command asked for it): take the
    /// keyboard without activating the app.
    func focusField() {
        if model.state != .input { go(.input, source: "focus") }
        let front = NSWorkspace.shared.frontmostApplication
        if front?.processIdentifier != getpid() { previousApp = front }
        panel.keyAllowed = true
        panel.makeKey()
        model.focusRequest += 1
        Log.line("keyboard", ["taken": true, "isKey": panel.isKeyWindow, "appActive": NSApp.isActive])
    }

    /// Give the keyboard back to the app that had it.
    func releaseKeyboard() {
        let wasKey = panel.isKeyWindow
        panel.keyAllowed = false
        if wasKey {
            panel.makeFirstResponder(nil)
            // Re-ordering a window that may no longer be key hands key focus
            // back to the active app's key window.
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
        if NSApp.isActive, let prev = previousApp, !prev.isTerminated {
            prev.activate()
        }
        previousApp = nil
        Log.line("keyboard", ["taken": false, "wasKey": wasKey, "isKey": panel.isKeyWindow, "appActive": NSApp.isActive])
    }

    // MARK: Pointer pass-through

    /// Island shape in global Cocoa coordinates.
    var islandScreenRect: CGRect {
        let r = model.shapeRect
        guard !r.isNull else { return .null }
        let f = panel.frame
        return CGRect(x: f.minX + r.minX, y: f.maxY - r.maxY, width: r.width, height: r.height)
    }

    private func tick() {
        tickCount += 1
        let island = islandScreenRect
        let p = NSEvent.mouseLocation
        let over = !island.isNull && Placement.hit(p, island: island, layout: model.layout)
        if panel.ignoresMouseEvents == over { panel.ignoresMouseEvents = !over }
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        OwnWindows.setTakingClicks(island.isNull ? [] : [Placement.quartz(island, primaryHeight: primaryH)])
        let fr = model.fieldRect
        panel.fieldRectInWindow = fr.isNull ? .null
            : CGRect(x: fr.minX, y: panel.frame.height - fr.maxY, width: fr.width, height: fr.height)
        // Follow the pointer to another screen while no task is running.
        if tickCount % 15 == 0, !model.state.isTask {
            let target = Self.pickScreen(keeping: nil)
            if target.displayID != screen.displayID { place("pointer-screen") }
        }
    }

    // MARK: Commands and state dump

    @objc private func onCommand(_ n: Notification) {
        guard let cmd = n.object as? String else { return }
        handle(cmd)
    }

    func handle(_ cmd: String) {
        switch cmd {
        case "next": next()
        case "focus-field": focusField()
        case "collapse": go(.idle, source: "command")
        case "marker-on": model.marker = true
        case "marker-off": model.marker = false
        case "dump": Log.line("dump", dump())
        case "quit":
            stop()
            NSApp.terminate(nil)
        default:
            if let s = IslandState(rawValue: cmd) { go(s, source: "command") } else { Log.line("unknown-command", ["command": cmd]) }
        }
    }

    func dump() -> [String: Any] {
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        let island = islandScreenRect
        return [
            "pid": Int(getpid()),
            "state": model.state.rawValue,
            "style": model.layout.style.rawValue,
            "screen": screen.name,
            "displayID": Int(screen.displayID),
            "windowNumber": panel.windowNumber,
            "level": panel.level.rawValue,
            "panelFrame": Log.rect(panel.frame),
            "panelFrameQuartz": Log.rect(Placement.quartz(panel.frame, primaryHeight: primaryH)),
            "islandFrame": Log.rect(island),
            "islandFrameQuartz": island.isNull ? [:] : Log.rect(Placement.quartz(island, primaryHeight: primaryH)),
            "isKey": panel.isKeyWindow,
            "appActive": NSApp.isActive,
            "ignoresMouseEvents": panel.ignoresMouseEvents,
            "onActiveSpace": panel.isOnActiveSpace,
            "visible": panel.isVisible,
            "sharingType": panel.sharingType == .none ? "none" : "readOnly",
            "reduceMotion": model.reduceMotion,
            "frontmost": NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "",
        ]
    }
}

enum LayoutDefaults {
    static let fallback = IslandLayout.syntheticExternal
}
