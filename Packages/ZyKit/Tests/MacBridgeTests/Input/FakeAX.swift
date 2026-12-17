import ApplicationServices
import CoreGraphics
import Foundation
import Synchronization
import TestSupport

@testable import AppCore
@testable import MacBridge

/// A fake accessibility tree: an application element with windows and
/// controls, in Quartz global points. Records every action and write in
/// order (`FakeApp.actions`), so tests can check what the input path did
/// through accessibility. No real app is involved.
class FakeInputNode: AXInputNode, @unchecked Sendable {
    // @unchecked: a test object used from one test at a time (the input
    // queue while a command runs, the test after it returns).

    var role: String
    var subrole = ""
    var title = ""
    var identifier = ""
    var label = ""
    var placeholder = ""
    var enabled = true
    var pid: pid_t
    var frame: CGRect?
    var actions: [String] = []
    /// AXValue.
    var text: String?
    var range: NSRange?
    var settable: Set<String> = []
    var scrollBars: (v: Double?, h: Double?)?

    /// What an action, a focus or a write reports.
    var pressOutcome: AXOutcome = .done
    var focusOutcome: AXOutcome = .done
    var writeOutcome: AXOutcome = .done
    var selectOutcome: AXOutcome = .done
    /// Whether an accepted write changes the text.
    var writesApply = true
    var valueReads = 0

    weak var parentNode: FakeInputNode?
    /// The application element at the root of this node's tree.
    var app: FakeApp? { (self as? FakeApp) ?? parentNode?.app }
    var kids: [FakeInputNode] = []

    init(_ role: String, pid: pid_t = InputTesting.fakeTarget.pid, frame: CGRect? = nil) {
        self.role = role
        self.pid = pid
        self.frame = frame
    }

    @discardableResult
    func add(_ child: FakeInputNode) -> FakeInputNode {
        child.parentNode = self
        kids.append(child)
        return child
    }

    var name: String { identifier.isEmpty ? role : identifier }

    var parent: (any AXInputNode)? { parentNode }
    var focused: (any AXInputNode)? { nil }
    var children: [any AXInputNode] { kids }
    var windows: [any AXInputNode] { [] }

    var selectedRange: NSRange? { range }

    func readValue() -> String? {
        valueReads += 1
        return text
    }

    func isSettable(_ name: String) -> Bool { settable.contains(name) }

    func perform(_ action: String) -> AXOutcome {
        app?.record("\(action) \(name)")
        return pressOutcome
    }

    func setFocused() -> AXOutcome {
        app?.record("focus \(name)")
        if focusOutcome == .done { app?.focusedNode = self }
        return focusOutcome
    }

    func select() -> AXOutcome {
        app?.record("select \(name)")
        return settable.contains(kAXSelectedAttribute) ? selectOutcome : .refused
    }

    func setText(_ attribute: String, _ new: String) -> AXOutcome {
        app?.record("write \(attribute) \(name)")
        guard settable.contains(attribute) else { return .refused }
        if writeOutcome != .refused, writesApply {
            let old = text ?? ""
            if attribute == kAXValueAttribute {
                text = new
            } else {
                let r = range ?? NSRange(location: old.utf16.count, length: 0)
                text = (old as NSString).replacingCharacters(in: r, with: new)
            }
            range = NSRange(location: (text ?? "").utf16.count, length: 0)
        }
        return writeOutcome
    }

    func setSelectedRange(_ r: NSRange) -> AXOutcome {
        guard settable.contains(kAXSelectedTextRangeAttribute) else { return .refused }
        range = r
        return .done
    }

    func same(_ other: any AXInputNode) -> Bool { (other as? FakeInputNode) === self }

    func element(at point: CGPoint) -> (any AXInputNode)? { deepest(at: point) }

    /// The smallest node at `point` (children before parents).
    func deepest(at point: CGPoint) -> FakeInputNode? {
        guard frame?.contains(point) ?? true else { return nil }
        for k in kids.reversed() {
            if let hit = k.deepest(at: point) { return hit }
        }
        return frame == nil ? nil : self
    }
}

/// The application element of the fake tree.
final class FakeApp: FakeInputNode, @unchecked Sendable {
    var focusedNode: FakeInputNode?
    var windowNodes: [FakeInputNode] = []
    private let log = Mutex<[String]>([])

    init(pid: pid_t = InputTesting.fakeTarget.pid) {
        super.init("AXApplication", pid: pid)
    }

    /// Accessibility actions and writes, in order ("AXPress ok-button",
    /// "focus name", "write AXSelectedText name").
    var actionsDone: [String] { log.withLock { $0 } }

    func record(_ entry: String) { log.withLock { $0.append(entry) } }

    /// A window with `frame`, holding the nodes added to it.
    @discardableResult
    func window(_ frame: CGRect) -> FakeInputNode {
        let w = FakeInputNode("AXWindow", pid: pid, frame: frame)
        w.parentNode = self
        windowNodes.append(w)
        return w
    }

    override var focused: (any AXInputNode)? { focusedNode }
    override var windows: [any AXInputNode] { windowNodes }

    override func element(at point: CGPoint) -> (any AXInputNode)? {
        for w in windowNodes {
            if let hit = w.deepest(at: point) { return hit }
        }
        return nil
    }
}

extension FakeInputNode {
    static func button(_ id: String, _ frame: CGRect) -> FakeInputNode {
        let b = FakeInputNode("AXButton", frame: frame)
        b.identifier = id
        b.title = id
        b.actions = [kAXPressAction]
        return b
    }

    static func textField(_ id: String, _ frame: CGRect, text: String = "") -> FakeInputNode {
        let f = FakeInputNode("AXTextField", frame: frame)
        f.identifier = id
        f.text = text
        f.range = NSRange(location: text.utf16.count, length: 0)
        f.settable = [kAXSelectedTextAttribute, kAXValueAttribute, kAXSelectedTextRangeAttribute, kAXFocusedAttribute]
        return f
    }
}

/// A poster that records events and lets the test play the app's part:
/// `receive` runs for each event that would have reached the process.
final class FakeAppPoster: EventPosting {
    private let inner: RecordingPoster
    private let receive: @Sendable (OSEvent) -> Void

    init(stop: InputStopSignal, receive: @escaping @Sendable (OSEvent) -> Void = { _ in }) {
        inner = RecordingPoster(stop: stop)
        self.receive = receive
    }

    var log: [RecordingPoster.Entry] { inner.log }
    var count: Int { inner.count }

    func post(_ e: OSEvent, to target: PostTarget) throws(PostError) {
        try inner.post(e, to: target)
        receive(e)
    }
}

extension InputTesting {
    /// A backend with accessibility on, over the fake tree `app`.
    static func axBackend(
        _ app: FakeApp, stop: InputStopSignal = InputStopSignal(), poster: (any EventPosting)? = nil,
        windows: [WindowInfo] = [WindowInfo(id: 7, ownerPID: fakeTarget.pid, bounds: CGRect(x: 0, y: 0, width: 1000, height: 1000))],
        opener: any AppOpening = NoOpener()
    ) -> MacInputBackend {
        var env = InputEnvironment(
            clock: ManualClock(), stop: stop, poster: poster ?? RecordingPoster(stop: stop), layout: KeyboardLayout(table: [:]),
            injected: InjectedInput(), windows: { windows }, isAlive: { _ in true }, canPost: { true }, opener: opener,
            useAccessibility: true, textSettle: 0, blockingSleep: { _ in })
        env.accessibility = { _ in app }
        return MacInputBackend(environment: env)
    }
}
