// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import AppKit
import ApplicationServices
import Dispatch

/// What to read for one frame.
public struct ElementReadRequest: Sendable, Equatable {
    public var frameSeq: UInt32
    /// The frame's pixels <-> global points.
    public var mapping: Mapping
    /// The task's target app: read whether or not it is in front.
    public var target: TargetProcess
    /// The app in front, when it is another app: only an open dialog of it
    /// is read (a system dialog over the target), never the rest of it.
    public var front: TargetProcess?
    /// Bundle ids of apps the user never wants looked at: never read.
    public var neverRead: Set<String>

    public init(
        frameSeq: UInt32, mapping: Mapping, target: TargetProcess, front: TargetProcess? = nil,
        neverRead: Set<String> = []
    ) {
        self.frameSeq = frameSeq
        self.mapping = mapping
        self.target = target
        self.front = front
        self.neverRead = neverRead
    }
}

/// Why no table was read. Raw values appear in logs.
public enum ElementReadFailure: String, Error, Sendable, Equatable {
    /// This process has no Accessibility permission.
    case noPermission = "no_permission"
    /// The target process exited (or its pid now belongs to another process).
    case targetGone = "target_gone"
    /// The target is this app itself.
    case ownProcess = "own_process"
    /// The target is on the user's "never look" list.
    case neverRead = "never_read"
    /// The app did not answer.
    case notResponding = "not_responding"
    /// The elements did not pass the table rules.
    case invalidTable = "invalid_table"
}

public enum ElementReadOutcome: Sendable {
    /// `unchanged`: the same table (same id) as the previous read, now for this frame.
    case table(ElementTable, unchanged: Bool)
    case unavailable(ElementReadFailure)
}

/// One read and what it cost.
public struct ElementRead: Sendable {
    public var outcome: ElementReadOutcome
    /// Wall time of the read.
    public var seconds: Double
    /// Accessibility nodes visited.
    public var visited: Int
    /// Why the walk of the target ended early; nil when it saw the whole tree.
    public var stop: WalkStop?

    public init(outcome: ElementReadOutcome, seconds: Double, visited: Int = 0, stop: WalkStop? = nil) {
        self.outcome = outcome
        self.seconds = seconds
        self.visited = visited
        self.stop = stop
    }

    public var table: ElementTable? {
        if case .table(let t, _) = outcome { return t }
        return nil
    }
}

/// Reads element tables. `AXWorker` reads real apps; tests use fakes.
public protocol ElementReading: Sendable {
    func read(_ request: ElementReadRequest) async -> ElementRead
}

/// The result of checking a listed element again right before acting on it.
public enum ElementRecheck: Sendable {
    /// Still the element the table listed.
    case same(ElementEntry<ElementRef<AXNode>>)
    /// Something else is there now; the reason is for logs and the model.
    case stale(String)
    /// No such table (older than the last 8) or no such number in it.
    case unknown
}

/// All accessibility reads of other apps, on one dedicated serial queue.
///
/// An actor whose executor is its own dispatch queue: every blocking
/// accessibility call runs there, never on the main thread or the shared
/// task pool, and reads never overlap. Each element read times out after
/// `AXNode.timeout` (0.08 s), and a whole walk after `limits.budget`.
public actor AXWorker: ElementReading {
    private let queue: DispatchSerialQueue
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let limits: ElementWalkLimits
    private let ownPID: pid_t
    private let trusted: @Sendable () -> Bool
    private let isAlive: @Sendable (TargetProcess) -> Bool
    private let now: @Sendable () -> Double
    private var maker = ElementTableMaker<AXNode>()
    private var manual = ManualAccessibilityLedger()

    public init(
        limits: ElementWalkLimits = ElementWalkLimits(),
        ownPID: pid_t = getpid(),
        trusted: @escaping @Sendable () -> Bool = { AXIsProcessTrusted() },
        isAlive: @escaping @Sendable (TargetProcess) -> Bool = { ProcessLookup.isAlive($0) },
        now: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }
    ) {
        queue = DispatchSerialQueue(label: "elements.accessibility-reader", qos: .userInitiated)
        self.limits = limits
        self.ownPID = ownPID
        self.trusted = trusted
        self.isAlive = isAlive
        self.now = now
    }

    /// Reads the target's table for one frame.
    public func read(_ request: ElementReadRequest) -> ElementRead {
        let start = now()
        func fail(_ why: ElementReadFailure, visited: Int = 0, stop: WalkStop? = nil) -> ElementRead {
            maker.forgetLast()
            return ElementRead(outcome: .unavailable(why), seconds: now() - start, visited: visited, stop: stop)
        }
        let target = request.target
        if let why = refusal(target, neverRead: request.neverRead) { return fail(why) }

        enableManualAccessibility(target)
        var walk = ElementWalk.collect(
            root: AXNode.application(pid: target.pid), mapping: request.mapping, limits: limits, now: now)
        if walk.stop == .notResponding, walk.found.isEmpty {
            return fail(.notResponding, visited: walk.visited, stop: walk.stop)
        }
        // A system dialog of the app in front, over the target: only the dialog.
        if let front = request.front, front.pid != target.pid, front.pid != ownPID,
            !neverRead(front, request.neverRead), isAlive(front)
        {
            let dialog = ElementWalk.collect(
                root: AXNode.application(pid: front.pid), mapping: request.mapping, limits: .dialog, only: [.dialog],
                now: now)
            walk.found = dialog.found + walk.found
            walk.visited += dialog.visited
        }
        do {
            let (table, unchanged) = try maker.make(
                walk.found, cut: walk.stop != nil, frameSeq: request.frameSeq, mapping: request.mapping,
                pid: target.pid)
            return ElementRead(
                outcome: .table(table, unchanged: unchanged), seconds: now() - start, visited: walk.visited,
                stop: walk.stop)
        } catch {
            return fail(.invalidTable, visited: walk.visited, stop: walk.stop)
        }
    }

    /// The target's focused element (role, name, dialog, where it sits),
    /// never its value. `.success(nil)`: nothing has focus.
    public func focus(of target: TargetProcess, neverRead: Set<String> = []) -> Result<FocusedElement?, ElementReadFailure> {
        if let why = refusal(target, neverRead: neverRead) { return .failure(why) }
        let root = AXNode.application(pid: target.pid)
        if case .unanswered = root.fields() { return .failure(.notResponding) }
        return .success(ElementWalk.focus(root: root))
    }

    /// Why `target` must not be read now; nil when it may.
    private func refusal(_ target: TargetProcess, neverRead list: Set<String>) -> ElementReadFailure? {
        guard trusted() else { return .noPermission }
        guard target.pid != ownPID else { return .ownProcess }
        guard !neverRead(target, list) else { return .neverRead }
        guard isAlive(target) else { return .targetGone }
        return nil
    }

    /// The element listed as `#n` in table `table`, while that table is one of the last 8.
    public func entry(table: String, n: Int) -> ElementEntry<ElementRef<AXNode>>? {
        maker.entry(table: table, n: n)
    }

    /// Reads `#n` of table `table` again: still the same element (role,
    /// name, frame, process) or not. A password field is never "the same".
    public func recheck(table: String, n: Int) -> ElementRecheck {
        guard let entry = maker.entry(table: table, n: n) else { return .unknown }
        let node = entry.ref.node
        guard case .value(let f) = node.fields() else { return .stale("element gone") }
        if ElementContext.isSecure(role: f.role, subrole: f.subrole) { return .stale("secure field") }
        let d = node.details()
        let snapshot = ElementSnapshot(
            role: f.role,
            name: ElementWalk.snapshotName(title: f.title, label: f.label, placeholder: d.placeholder, identifier: d.identifier),
            frame: f.frame.map { [Double($0.minX), Double($0.minY), Double($0.width), Double($0.height)] } ?? [],
            enabled: d.enabled, pid: node.pid)
        if let why = ElementCheck.changed(entry.snapshot, snapshot) { return .stale(why) }
        return .same(entry)
    }

    /// Which of `numbers` in table `table` sit inside a web page, as the
    /// walk saw them. Numbers the table does not (or no longer) know are left out.
    public func webArea(table: String, numbers: [Int]) -> [Int: Bool] {
        var out: [Int: Bool] = [:]
        for n in numbers {
            if let entry = maker.entry(table: table, n: n) { out[n] = entry.ref.traits.inWebArea }
        }
        return out
    }

    /// Forget every table (the task ended or the target changed).
    public func reset() { maker.reset() }

    /// Sets `AXManualAccessibility` back off in every process this reader
    /// turned it on for and that is still the same process. Call when
    /// reading stops (the task ended, the app quits).
    public func restoreManualAccessibility() {
        for process in manual.flipped where isAlive(process) {
            AXNode.application(pid: process.pid).set(ManualAccessibilityLedger.attribute, kCFBooleanFalse)
        }
        manual = ManualAccessibilityLedger()
    }

    /// Processes this reader turned the flag on for (for tests and logs).
    public var manualAccessibilityFlipped: [TargetProcess] { manual.flipped }

    private func neverRead(_ process: TargetProcess, _ list: Set<String>) -> Bool {
        guard !list.isEmpty else { return false }
        let bundle = process.bundleID ?? NSRunningApplication(processIdentifier: process.pid)?.bundleIdentifier
        return bundle.map(list.contains) ?? false
    }

    private func enableManualAccessibility(_ process: TargetProcess) {
        let t = now()
        guard manual.due(process, now: t) else { return }
        let app = NSRunningApplication(processIdentifier: process.pid)
        let electron =
            app?.bundleURL.map {
                FileManager.default.fileExists(atPath: $0.appending(path: ManualAccessibilityLedger.electronFramework).path)
            } ?? false
        guard ManualAccessibilityLedger.wants(bundleID: process.bundleID ?? app?.bundleIdentifier, electron: electron) else {
            manual.skip(process)
            return
        }
        let root = AXNode.application(pid: process.pid)
        let (err, value) = root.read(ManualAccessibilityLedger.attribute)
        let outcome = ManualAccessibilityLedger.turnOn(
            current: err == .success ? value as? Bool : nil, supported: err != .attributeUnsupported,
            set: { root.set(ManualAccessibilityLedger.attribute, kCFBooleanTrue) == .success })
        manual.record(process, outcome, now: t)
    }
}
