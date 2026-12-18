import AppCore
import AppKit
import ApplicationServices
import Dispatch

/// Live facts about the app a task acts on, read through accessibility and
/// the window server just before a line runs (`TargetProbe` for the real Mac).
///
/// The target is the app the round acts on: the last app `process(for:)`
/// resolved (the task loop asks for it at the start of every round), or the
/// one given to `setTarget`. Focus and the element under a point are read
/// from that app only, never from the app in front, so in background mode
/// the user's own app is never looked into. An app on the user's "never
/// look" list, this app itself, and a target that is gone or without
/// Accessibility permission all answer "unknown".
///
/// Like `AXWorker`, an actor on its own serial queue: the accessibility
/// calls block, so they never run on the main thread or the shared pool.
/// Values (typed text) are never read, with one exception: the value of a
/// focused browser address bar (never a password field), which the
/// new-site check of Return needs.
public actor MacTargetProbe: TargetProbe {
    private let queue: DispatchSerialQueue
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let reader: AXWorker
    private let ownPID: pid_t
    private let trusted: @Sendable () -> Bool
    private var target: TargetProcess?
    private var neverRead: Set<String>

    /// `reader` must be the reader whose tables the task plans on: rereading
    /// `#N` looks the element up in its tables.
    public init(
        reader: AXWorker, neverRead: Set<String> = [], ownPID: pid_t = getpid(),
        trusted: @escaping @Sendable () -> Bool = { AXIsProcessTrusted() }
    ) {
        queue = DispatchSerialQueue(label: "elements.target-probe", qos: .userInitiated)
        self.reader = reader
        self.neverRead = neverRead
        self.ownPID = ownPID
        self.trusted = trusted
    }

    /// The app the next lines act on (nil: none, everything reads "unknown").
    public func setTarget(_ target: TargetProcess?) { self.target = target }

    public var currentTarget: TargetProcess? { target }

    /// Bundle ids of apps never to read.
    public func setNeverRead(_ list: Set<String>) { neverRead = list }

    // MARK: TargetProbe

    public func frontApp() async -> AppRef? { currentFrontApp() }

    private func currentFrontApp() -> AppRef? {
        guard let pid = Self.frontPID(), let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        return AppRef(name: app.localizedName ?? "", bundleID: app.bundleIdentifier, pid: pid)
    }

    /// Brings the app forward (takeover mode only) and checks, for up to
    /// half a second, that it reads back as the app in front.
    public func activate(_ app: AppExpectation) async -> Bool {
        guard let pid = app.pid, pid != ownPID, let running = NSRunningApplication(processIdentifier: pid) else {
            return false
        }
        if let front = currentFrontApp(), app.matches(front) { return true }
        guard running.activate() else { return false }
        for _ in 0..<25 {
            if let front = currentFrontApp(), app.matches(front) { return true }
            usleep(20_000)
        }
        return false
    }

    /// The running process of `app`, which becomes the target.
    public func process(for app: AppRef) async -> TargetProcess? {
        guard let found = ProcessLookup.target(pid: app.pid), Self.sameApp(app, found) else { return nil }
        target = found
        return found
    }

    public func focus() async -> FocusInfo? {
        guard let t = readable() else { return nil }
        let app = AXNode.application(pid: t.pid)
        guard let focused = ElementWalk.focus(root: app) else { return nil }
        var info = Self.focusInfo(focused)
        let running = NSRunningApplication(processIdentifier: t.pid)
        let ref = AppRef(name: running?.localizedName ?? "", bundleID: t.bundleID ?? running?.bundleIdentifier, pid: t.pid)
        if Self.readsValue(info, app: ref) {
            // Read again from the same focused node only when it is still
            // the address bar the rules recognised.
            if let node = app.focused, let again = ElementWalk.focus(root: app), Self.focusInfo(again) == info {
                info.value = node.value
            }
        }
        return info
    }

    /// The focused element's value is read only for a browser address bar:
    /// Return there checks the address about to open. Never for a password
    /// field (its role is reported as `AXSecureTextField`, which no address
    /// bar rule accepts).
    static func readsValue(_ info: FocusInfo, app: AppRef?) -> Bool {
        info.element.role != "AXSecureTextField" && ReturnRule.isAddressBar(info, app: app)
    }

    public func secureInput() async -> Bool { SecureInput.isEnabled }

    /// The target's element under a point of `frame`, asked of the target
    /// itself (so a window of another app over it does not answer).
    public func element(atX x: Int, y: Int, frame: Frame) async -> PointHit? {
        guard let t = readable() else { return nil }
        let g = frame.mapping.toGlobal(Double(x), Double(y))
        let app = AXNode.application(pid: t.pid)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app.element, Float(g.x), Float(g.y), &hit) == .success, let hit
        else { return nil }
        let node = AXNode(hit)
        guard node.pid == t.pid, case .value(let f) = node.fields() else { return nil }
        let d = node.details()
        let secure = ElementContext.isSecure(role: f.role, subrole: f.subrole)
        let surroundings = Self.surroundings(of: node)
        let element = RuleElement(
            role: secure ? "AXSecureTextField" : ElementWalk.reportedRole(role: f.role, subrole: f.subrole),
            subrole: f.subrole.nilIfEmpty, title: f.title.nilIfEmpty, label: f.label.nilIfEmpty,
            placeholder: d.placeholder.nilIfEmpty, help: d.help.nilIfEmpty, identifier: d.identifier.nilIfEmpty,
            ancestor: surroundings.ancestor.nilIfEmpty, dialog: surroundings.dialog.nilIfEmpty)
        let rect = f.frame.flatMap { Self.pixelRect($0, mapping: frame.mapping) } ?? PixelRect(x: x, y: y, width: 1, height: 1)
        return PointHit(x: x, y: y, element: element, rect: rect, inWebArea: surroundings.inWebArea)
    }

    public func reread(_ element: UIElementInfo, in table: ElementTable) async -> AppCore.ElementRecheck {
        guard readable() != nil else { return .unknown }
        return Self.recheck(await reader.recheck(table: table.id, n: element.id), listed: element)
    }

    public func webArea(of table: ElementTable) async -> [Int: Bool] {
        await reader.webArea(table: table.id, numbers: Array(table.items.keys))
    }

    // MARK: Pure parts

    /// The focused element as the safety rules read it.
    static func focusInfo(_ f: FocusedElement) -> FocusInfo {
        FocusInfo(
            element: RuleElement(
                role: f.role, subrole: f.subrole.nilIfEmpty, title: f.name.nilIfEmpty,
                identifier: f.identifier.nilIfEmpty, dialog: f.dialog.nilIfEmpty),
            inWebArea: f.traits.inWebArea, inToolbar: f.traits.inToolbar, value: nil)
    }

    /// The reader's recheck, as the command runner reads it.
    static func recheck(_ r: MacBridge.ElementRecheck, listed: UIElementInfo) -> AppCore.ElementRecheck {
        switch r {
        case .same: .found(listed)
        case .stale(let why) where why == "element gone": .gone
        case .stale(let why): .changed(why)
        case .unknown: .unknown
        }
    }

    /// Same app: the pid's process is the app named (bundle ids agree when both are known).
    static func sameApp(_ app: AppRef, _ found: TargetProcess) -> Bool {
        guard let a = app.bundleID, let b = found.bundleID else { return true }
        return a == b
    }

    /// A global rectangle in screenshot pixels, clipped to the screenshot; nil when nothing is left.
    static func pixelRect(_ r: CGRect, mapping m: Mapping) -> PixelRect? {
        let d = m.display
        guard d.widthPt > 0, d.heightPt > 0 else { return nil }
        let sx = Double(m.shotW) / d.widthPt, sy = Double(m.shotH) / d.heightPt
        let x0 = max(0, Int(((r.minX - d.x) * sx).rounded())), y0 = max(0, Int(((r.minY - d.y) * sy).rounded()))
        let x1 = min(m.shotW, Int(((r.maxX - d.x) * sx).rounded())), y1 = min(m.shotH, Int(((r.maxY - d.y) * sy).rounded()))
        guard x1 > x0, y1 > y0 else { return nil }
        return PixelRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    // MARK: Live parts

    /// The target, when it may be read now.
    private func readable() -> TargetProcess? {
        guard let t = target, trusted(), t.pid != ownPID, ProcessLookup.isAlive(t) else { return nil }
        if !neverRead.isEmpty {
            let bundle = t.bundleID ?? NSRunningApplication(processIdentifier: t.pid)?.bundleIdentifier
            if let bundle, neverRead.contains(bundle) { return nil }
        }
        return t
    }

    /// The nearest named ancestor, the dialog around the node and whether it
    /// sits in a web page, walking up to its window.
    private static func surroundings(of node: AXNode, maxDepth: Int = 32) -> (ancestor: String, dialog: String, inWebArea: Bool) {
        var ancestor = ""
        var dialog = ""
        var web = false
        var p = node.parent
        var depth = 0
        while let n = p, depth < maxDepth {
            depth += 1
            guard case .value(let a) = n.fields(), a.role != "AXApplication" else { break }
            let own = a.title.isEmpty ? a.label : a.title
            if ancestor.isEmpty, a.role != "AXWindow", !own.isEmpty { ancestor = own }
            if dialog.isEmpty, ElementContext.isDialog(role: a.role, subrole: a.subrole, title: own) {
                dialog = ElementContext.dialogText(of: n, title: own)
            }
            if a.role == "AXWebArea" { web = true }
            if a.role == "AXWindow" { break }
            p = n.parent
        }
        return (ancestor, dialog, web)
    }

    /// The process with keyboard focus, asked of the system each time
    /// (`NSWorkspace.frontmostApplication` only updates when this process's
    /// main run loop turns); Launch Services when accessibility cannot answer.
    ///
    /// No messaging timeout is set here: on the system-wide element it is
    /// the timeout of every accessibility call this process makes, so
    /// presses and reads in every app would give up after it.
    static func frontPID() -> pid_t? {
        var value: CFTypeRef?
        let system = AXUIElementCreateSystemWide()
        if AXUIElementCopyAttributeValue(system, kAXFocusedApplicationAttribute as CFString, &value) == .success,
            let value, CFGetTypeID(value) == AXUIElementGetTypeID()
        {
            var pid: pid_t = 0
            // The type was checked just above.
            if AXUIElementGetPid(unsafeDowncast(value, to: AXUIElement.self), &pid) == .success, pid > 0 { return pid }
        }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier
    }
}
