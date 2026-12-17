// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import ApplicationServices
import CoreGraphics
import Foundation
import LegacyCapture
import Synchronization

/// Decides, for every frame, what to black out and when to send nothing:
/// password fields and never-look apps.
///
/// - The focused element, web pages that hide their focus, and Accessibility
///   being off are judged by `SecureFieldMask` (carried over unchanged): a
///   focused password field is blacked out, and a focus that cannot be
///   checked holds the frame.
/// - Other password fields come from background scans (bounded by element
///   count and time). The whole screen scans the front app, the target app
///   (`setTarget`), and every other app with a visible window, the others in
///   turn by visible area, largest first. Frames are held until the front and
///   target apps have been scanned; another app's windows are blacked out
///   where they show until its first scan is done.
/// - Never-look apps are never scanned or probed. On the whole screen their
///   windows are blacked out where no other window covers them (the capture
///   filter also leaves them out); a window of one found before the registry
///   knew it holds the frame. Sharing one of them as the single app holds
///   every frame.
public final class PasswordMask: FrameMasker {
    /// Timing of the background scans. Initial values, adjustable after measuring.
    public struct Settings: Sendable {
        /// The front and target apps are scanned again after this long (s).
        public var requiredTTL = 0.5
        /// The other visible apps take turns: at most one rescan this often (s).
        public var rotation = 0.5
        /// Scan results of processes not seen for this long are dropped (s).
        public var forgetAfter = 10.0

        public init() {}
    }

    /// What the mask reads from the Mac; replaced in tests.
    public struct Environment: Sendable {
        /// This app: its windows are never in frames and never scanned.
        public var ownPID: pid_t
        /// On-screen windows, front to back, every layer.
        public var windows: @Sendable () -> [WindowInfo]
        /// A process's start time (nil when it is gone), so a reused pid is never mistaken for the old process.
        public var started: @Sendable (pid_t) -> Date?
        /// Password fields in one process's windows: bounds only, bounded in time and elements.
        public var scan: @Sendable (pid_t) -> SecureFieldMask.Scan
        public var now: @Sendable () -> Double
        public var background: @Sendable (@escaping @Sendable () -> Void) -> Void
        /// Windows of system processes that never hold password fields (the
        /// Dock, the menu bar and its items): not scanned, not blacked out.
        public var isSystemWindow: @Sendable (WindowInfo) -> Bool

        public init(ownPID: pid_t, windows: @escaping @Sendable () -> [WindowInfo], started: @escaping @Sendable (pid_t) -> Date?,
                    scan: @escaping @Sendable (pid_t) -> SecureFieldMask.Scan, now: @escaping @Sendable () -> Double,
                    background: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void,
                    isSystemWindow: @escaping @Sendable (WindowInfo) -> Bool) {
            self.ownPID = ownPID
            self.windows = windows
            self.started = started
            self.scan = scan
            self.now = now
            self.background = background
            self.isSystemWindow = isSystemWindow
        }

        /// The real Mac.
        public static func live() -> Environment {
            Environment(
                ownPID: getpid(),
                windows: { WindowStack.onScreen() },
                started: { ProcessLookup.startTime(pid: $0) },
                scan: { SecureFieldMask.scanSecure(pid: $0) },
                now: { ProcessInfo.processInfo.systemUptime },
                background: { DispatchQueue.global(qos: .utility).async(execute: $0) },
                isSystemWindow: { w in
                    SecureFieldMask.isSystemNonFocusOwner(name: w.ownerName, pid: w.ownerPID, path: SecureFieldMask.processPath)
                        || SecureFieldMask.isStatusItem(layer: w.layer, rect: w.bounds, menuBars: SecureFieldMask.MenuBars.shared.current)
                })
        }
    }

    private struct Entry {
        var started: Date
        var at: Double
        var rects: [CGRect]
    }

    private struct State {
        var target: TargetProcess?
        var cache: [pid_t: Entry] = [:]
        /// What the last frame needed scanned: front and target, then the others by visible area.
        var required: [pid_t] = []
        var others: [pid_t] = []
        var scanning = false
        var lastRotation = -Double.infinity
        var cappedLogged = Set<pid_t>()
    }

    private let focus: SecureFieldMask
    private let neverLook: NeverLookGuard
    private let env: Environment
    private let settings: Settings
    private let log: @Sendable (String) -> Void
    private let state = Mutex(State())
    /// One frame at a time: the focus probe and the plan of scans.
    private let serial = Mutex(())

    /// `focus`: the focused-element and web-page checks (its own scan is
    /// turned off; this mask scans instead). `log`: local log lines only.
    public init(focus: SecureFieldMask, neverLook: NeverLookGuard, environment: Environment,
                settings: Settings = Settings(), log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.focus = focus
        self.neverLook = neverLook
        self.env = environment
        self.settings = settings
        self.log = log
        focus.scan = { _ in SecureFieldMask.Scan(rects: []) }
        focus.onLog = { log($0) }
    }

    /// The real Mac: the live focus probe, which never reads a never-look app.
    public static func live(neverLook: NeverLookGuard, settings: Settings = Settings(),
                            log: @escaping @Sendable (String) -> Void = { _ in }) -> PasswordMask {
        let focus = SecureFieldMask()
        let prober = Prober()
        focus.focused = { scope in
            probeFocused(scope, prober: prober) { neverLook.isNeverLook(pid: $0) }
        }
        return PasswordMask(focus: focus, neverLook: neverLook, environment: .live(), settings: settings, log: log)
    }

    /// The app the task acts on: scanned like the front app, so frames wait
    /// for its scan too, even when it is in the background.
    public func setTarget(_ target: TargetProcess?) {
        state.withLock { $0.target = target }
    }

    /// The session ended: apps asked to expose their accessibility tree for
    /// the scans are set back.
    public func endSession() {
        SecureFieldMask.restoreManualAccessibility()
    }

    // MARK: The verdict

    public func verdict(_ scope: FrameMaskScope) -> FrameMaskVerdict {
        serial.withLock { _ in decide(scope) }
    }

    private func decide(_ scope: FrameMaskScope) -> FrameMaskVerdict {
        switch scope {
        case .app(let pid):
            if neverLook.isNeverLook(pid: pid) {
                return .hold(.excludedAppVisible, detail: "frame held: the shared app is on the never-look list")
            }
            let fields: [CGRect]
            switch focus.verdict(.app(pid)) {
            case .hold(let why): return .hold(.cannotMask, detail: why.rawValue)
            case .mask(let rects): fields = rects
            }
            return scanned(required: [pid], others: [], fields: fields, unscanned: [:])
        case .screen(let front):
            let stack = env.windows()
            // Never-look apps first: nothing of them is ever read.
            var never = Set<pid_t>()
            var found = false
            for pid in Set(stack.map(\.ownerPID)) where pid != env.ownPID && neverLook.isNeverLook(pid: pid) {
                never.insert(pid)
                if neverLook.registry.insert(pid) { found = true }
            }
            if found {
                return .hold(.excludedAppVisible, detail: "frame held: a never-look app showed a window before it was left out")
            }
            var fields: [CGRect]
            switch focus.verdict(.screen(front: front)) {
            case .hold(let why): return .hold(.cannotMask, detail: why.rawValue)
            case .mask(let rects): fields = rects
            }
            let own = env.ownPID
            // What the frame shows in front of a window: normal (layer 0)
            // windows of apps the frame includes. Other levels may be
            // transparent overlays, so they never count as covering.
            let parts = VisibleWindows.parts(stack) { $0.layer == 0 && $0.ownerPID != own && !never.contains($0.ownerPID) }
            var area: [pid_t: Double] = [:]
            var unscanned: [pid_t: [CGRect]] = [:]
            for (w, visible) in zip(stack, parts) where !visible.isEmpty && w.ownerPID != own {
                if never.contains(w.ownerPID) {
                    fields += visible
                } else if !env.isSystemWindow(w) {
                    area[w.ownerPID, default: 0] += VisibleWindows.area(visible)
                    unscanned[w.ownerPID, default: []] += visible
                }
            }
            let target = state.withLock { $0.target }
            var required: [pid_t] = []
            for pid in [front, target.flatMap { t in env.started(t.pid) == t.startedAt ? t.pid : nil }].compactMap({ $0 })
            where pid != own && !never.contains(pid) && !required.contains(pid) {
                required.append(pid)
            }
            // Largest visible area first; equal areas by pid, so the order is stable.
            let others = area.keys.filter { !required.contains($0) }.sorted { a, b in
                area[a]! != area[b]! ? area[a]! > area[b]! : a < b
            }
            return scanned(required: required, others: others, fields: fields, unscanned: unscanned)
        }
    }

    /// The frame's mask from the scans: held while a required app has no
    /// scan of its current process yet; another app's visible parts are
    /// blacked out until its first scan. Starts the next scan.
    private func scanned(required: [pid_t], others: [pid_t], fields: [CGRect], unscanned: [pid_t: [CGRect]]) -> FrameMaskVerdict {
        let starts = Dictionary(uniqueKeysWithValues: (required + others).map { ($0, env.started($0)) })
        let now = env.now()
        let verdict: FrameMaskVerdict = state.withLock { s in
            s.required = required
            s.others = others
            let seen = Set(required + others)
            s.cache = s.cache.filter { seen.contains($0.key) || now - $0.value.at < settings.forgetAfter }
            func current(_ pid: pid_t) -> Entry? {
                guard let e = s.cache[pid], let started = starts[pid] ?? nil, e.started == started else { return nil }
                return e
            }
            var out = fields
            for pid in required {
                guard let e = current(pid) else {
                    return .hold(.cannotMask, detail: "frame held: the front or target app has not been checked for password fields yet")
                }
                out += e.rects
            }
            for pid in others {
                out += current(pid)?.rects ?? unscanned[pid] ?? []
            }
            return .mask(out)
        }
        pump()
        return verdict
    }

    /// Starts the next background scan when none runs: a required app with
    /// no scan, then another app with none (largest first), then a required
    /// app whose scan is older than `requiredTTL`, then, once per
    /// `rotation`, the other app scanned longest ago.
    private func pump() {
        let now = env.now()
        let next: (pid_t, Date)? = state.withLock { s in
            guard !s.scanning else { return nil }
            func age(_ pid: pid_t) -> Double? {
                guard let e = s.cache[pid], let started = env.started(pid), e.started == started else { return nil }
                return now - e.at
            }
            var pick: pid_t?
            if let p = s.required.first(where: { age($0) == nil }) ?? s.others.first(where: { age($0) == nil }) {
                pick = p
            } else if let p = s.required.first(where: { (age($0) ?? .infinity) >= settings.requiredTTL }) {
                pick = p
            } else if now - s.lastRotation >= settings.rotation,
                      let p = s.others.filter({ (age($0) ?? .infinity) >= settings.rotation }).max(by: { age($0)! < age($1)! }) {
                s.lastRotation = now
                pick = p
            }
            guard let pick, let started = env.started(pick) else { return nil }
            s.scanning = true
            return (pick, started)
        }
        guard let (pid, started) = next else { return }
        env.background { [self] in
            let found = env.scan(pid)
            let first = state.withLock { s -> Bool in
                s.cache[pid] = Entry(started: started, at: env.now(), rects: found.rects)
                s.scanning = false
                return found.capped && s.cappedLogged.insert(pid).inserted
            }
            if first {
                log("password scan of pid \(pid) stopped at its limit (1500 elements or 0.3 s): password fields past it are not hidden")
            }
            pump()
        }
    }

    // MARK: The live focus probe

    /// `SecureFieldMask.probeFocused`, except that a never-look app (`skip`)
    /// is never asked for anything: not for its focused element, not for
    /// its accessibility tree. Its focus counts as no password field: its
    /// windows are blacked out or left out anyway.
    static func probeFocused(_ scope: SecureFieldMask.Scope, prober: Prober,
                             skip: @escaping @Sendable (pid_t) -> Bool) -> SecureFieldMask.FocusedField {
        prober.run(limit: SecureFieldMask.focusWait) {
            switch scope {
            case .screen(let front):
                if let front, !skip(front) { SecureFieldMask.enableManualAccessibility(pid: front) }
            case .app(let pid):
                if !skip(pid) { SecureFieldMask.enableManualAccessibility(pid: pid) }
            }
            return SecureFieldMask.focusedField(scope, skipping(SecureFieldMask.liveAX, skip: skip, pid: axPID))
        }
    }

    /// `ops` with every focused-element read refused for `skip`'s processes.
    /// An element whose process cannot be told fails (the frame holds).
    static func skipping<E>(_ ops: SecureFieldMask.AXOps<E>, skip: @escaping (pid_t) -> Bool,
                            pid: @escaping (E) -> pid_t?) -> SecureFieldMask.AXOps<E> {
        var out = ops
        let read = ops.focused
        out.focused = { element in
            guard let p = pid(element) else { return .failed(.failure) }
            return skip(p) ? .absent : read(element)
        }
        return out
    }

    static func axPID(_ element: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success ? pid : nil
    }
}
