import AppCore
import CoreGraphics
import Foundation
import MacBridge

/// A small accessibility tree for walk tests. Counts what the walk reads,
/// so tests can prove a password field's value and children are never read.
final class FakeNode: AXTreeNode, @unchecked Sendable {
    // @unchecked: a test builds the tree first, then walks it on one thread.
    let role: String
    let subrole: String
    let title: String
    let label: String
    let identifier: String
    let placeholder: String
    let help: String
    let enabled: Bool
    let frame: CGRect?
    let storedValue: String?
    var children: [FakeNode] = []
    weak var parentNode: FakeNode?
    var windowList: [FakeNode] = []
    var menuBar: [FakeNode] = []
    var selected = false
    var focus: FakeNode?
    /// Answers every read as "no answer in time".
    var hung = false
    let pid: pid_t

    /// Reads made through the walk, by kind.
    private(set) var fieldReads = 0
    private(set) var valueReads = 0
    private(set) var detailReads = 0

    init(
        _ role: String, subrole: String = "", title: String = "", label: String = "", identifier: String = "",
        placeholder: String = "", help: String = "", value: String? = nil, enabled: Bool = true,
        frame: CGRect? = CGRect(x: 10, y: 10, width: 40, height: 20), pid: pid_t = 42, children: [FakeNode] = []
    ) {
        self.role = role
        self.subrole = subrole
        self.title = title
        self.label = label
        self.identifier = identifier
        self.placeholder = placeholder
        self.help = help
        self.storedValue = value
        self.enabled = enabled
        self.frame = frame
        self.pid = pid
        add(children)
    }

    @discardableResult
    func add(_ nodes: [FakeNode]) -> FakeNode {
        for n in nodes { n.parentNode = self }
        children += nodes
        return self
    }

    var parent: FakeNode? { parentNode }
    var value: String? {
        valueReads += 1
        return storedValue
    }

    func fields() -> AXRead<AXFields<FakeNode>> {
        fieldReads += 1
        if hung { return .unanswered }
        return .value(AXFields(role: role, subrole: subrole, title: title, label: label, frame: frame, children: children))
    }

    func details() -> AXDetails {
        detailReads += 1
        return AXDetails(identifier: identifier, placeholder: placeholder, help: help, enabled: enabled)
    }

    var allWindows: [FakeNode] { windowList }
    var menuBarItems: [FakeNode] { menuBar }
    var isSelected: Bool { selected }
    var focused: FakeNode? { focus }
    /// The app's focused window; nil unless a test sets it.
    var focusWindow: FakeNode?
    var focusedWindow: FakeNode? { focusWindow }
    /// This element's own AXFocused flag.
    var focusFlag = false
    var hasFocus: Bool { focusFlag }
    func same(as other: FakeNode) -> Bool { self === other }

    /// Every node below (not including) this one.
    var descendants: [FakeNode] { children.flatMap { [$0] + $0.descendants } }

    /// An application whose windows are `windows`.
    static func app(_ windows: [FakeNode], pid: pid_t = 42) -> FakeNode {
        let app = FakeNode("AXApplication", frame: nil, pid: pid)
        app.add(windows)
        app.windowList = windows
        return app
    }

    static func window(
        _ children: [FakeNode], title: String = "Main", frame: CGRect = CGRect(x: 0, y: 0, width: 800, height: 600),
        subrole: String = ""
    ) -> FakeNode {
        FakeNode("AXWindow", subrole: subrole, title: title, frame: frame, children: children)
    }
}

enum WalkFixtures {
    /// A 1000 x 800 point display shown as a 1000 x 800 pixel frame.
    static let mapping = Mapping(
        shotW: 1000, shotH: 800, display: DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 1000, heightPt: 800, scale: 1))

    /// A clock that moves on by `step` seconds every time it is read.
    final class SteppingClock: @unchecked Sendable {
        // @unchecked: read from one thread only (the walk).
        private(set) var t = 0.0
        let step: Double
        init(step: Double) { self.step = step }
        func now() -> Double {
            t += step
            return t
        }
    }

    static func walk(
        _ root: FakeNode, limits: ElementWalkLimits = ElementWalkLimits(), only: Set<Layer>? = nil
    ) -> ElementWalkResult<FakeNode> {
        ElementWalk.collect(root: root, mapping: mapping, limits: limits, only: only, now: { 0 })
    }

    static func button(_ title: String, x: Double = 10, y: Double = 10, enabled: Bool = true) -> FakeNode {
        FakeNode("AXButton", title: title, enabled: enabled, frame: CGRect(x: x, y: y, width: 60, height: 20))
    }

    static func text(_ value: String, x: Double = 10, y: Double = 10) -> FakeNode {
        FakeNode("AXStaticText", value: value, frame: CGRect(x: x, y: y, width: 80, height: 16))
    }
}
