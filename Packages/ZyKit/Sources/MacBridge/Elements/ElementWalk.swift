// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import CoreGraphics
import Foundation

/// A node of an accessibility tree as the element walk reads it: `AXNode`
/// for a real app, or a small fake tree in tests.
public protocol AXTreeNode: ContextNode {
    /// Role, names, frame and children in one read.
    func fields() -> AXRead<AXFields<Self>>
    /// Identifier, placeholder, help and enabled state, for a listed element.
    func details() -> AXDetails
    var frame: CGRect? { get }
    var pid: pid_t { get }
    var allWindows: [Self] { get }
    var menuBarItems: [Self] { get }
    var isSelected: Bool { get }
    var focused: Self? { get }
    /// The application's focused window.
    var focusedWindow: Self? { get }
    /// AXFocused of this element itself.
    var hasFocus: Bool { get }
    func same(as other: Self) -> Bool
}

/// The answer to one accessibility read.
public enum AXRead<Value> {
    case value(Value)
    /// The element no longer exists, or has nothing to say.
    case gone
    /// The app did not answer within the messaging timeout.
    case unanswered
}

extension AXNode: AXTreeNode {}

/// Where an element sits, for the safety rules: web pages can name their
/// buttons anything, and a browser's address bar is a text field in the
/// toolbar outside any web page.
public struct ElementTraits: Hashable, Sendable {
    /// Inside an `AXWebArea` (web content).
    public var inWebArea: Bool
    /// Inside an `AXToolbar`.
    public var inToolbar: Bool

    public init(inWebArea: Bool = false, inToolbar: Bool = false) {
        self.inWebArea = inWebArea
        self.inToolbar = inToolbar
    }
}

/// One element the walk lists, before numbering.
public struct WalkedElement<Node> {
    public var node: Node
    /// Rectangle in frame pixels; `id` is still 0.
    public var info: UIElementInfo
    public var snapshot: ElementSnapshot
    public var traits: ElementTraits
}

/// Bounds of one walk. A hung or huge app must never stall the reader.
public struct ElementWalkLimits: Sendable, Equatable {
    /// Elements collected before ordering (three times what is listed, so
    /// ordering can still put actionable ones first).
    public var collect: Int
    /// Nodes visited at most.
    public var maxNodes: Int
    /// Seconds one walk may take in all. Value can be tuned.
    public var budget: Double
    /// Consecutive unanswered reads after which the app counts as not responding.
    public var maxUnanswered: Int

    public init(
        collect: Int = ElementTableBuilder.maxElements * 3, maxNodes: Int = 4000, budget: Double = 1.5,
        maxUnanswered: Int = 3
    ) {
        self.collect = collect
        self.maxNodes = maxNodes
        self.budget = budget
        self.maxUnanswered = maxUnanswered
    }

    /// For an open system dialog of the app in front: small, it is one dialog.
    public static let dialog = ElementWalkLimits(collect: 60, maxNodes: 400, budget: 0.3)
}

/// Why a walk ended before the whole tree was seen.
public enum WalkStop: String, Sendable, Equatable {
    case nodeCap = "node_cap"
    case collectCap = "collect_cap"
    case timeBudget = "time_budget"
    case notResponding = "not_responding"
}

public struct ElementWalkResult<Node> {
    public var found: [WalkedElement<Node>]
    public var visited: Int
    /// nil when the whole tree was walked.
    public var stop: WalkStop?
}

/// Reads an app's elements: the walk behind Freefall's `ax.query` and
/// element table, with its rules kept:
///
/// - Only the given app's tree, from its own application element.
/// - Password fields are never listed, their value is never read, and
///   nothing under them is walked.
/// - Open menus, popovers, sheets and dialogs are walked first, so the node
///   and element caps never cut them for controls behind them.
/// - An element is listed when its top-left corner is on the frame's display.
public enum ElementWalk {
    public static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"]
    public static let pressRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXMenuItem", "AXMenuButton", "AXPopUpButton",
        "AXLink", "AXDisclosureTriangle", "AXMenuBarItem", "AXTab",
    ]
    /// Roles that are listed at all.
    public static let roles: Set<String> = textRoles.union(pressRoles).union([
        "AXStaticText", "AXCell", "AXRow", "AXImage", "AXLink", "AXDisclosureTriangle",
    ])
    /// Roles the model acts on directly (listed first).
    public static let actionable: Set<String> = textRoles.union(pressRoles).union(["AXCell", "AXRow"])
    /// Longest value kept per element (the table builder shortens further).
    static let valueLimit = 120

    /// The role the model sees. A search field is a text field with subrole
    /// AXSearchField and is reported as AXSearchField: the safety rules let
    /// Return there search without asking, and never trust a field's label
    /// for that ("Email address" is a form field).
    public static func reportedRole(role: String, subrole: String) -> String {
        role == "AXTextField" && subrole == "AXSearchField" ? "AXSearchField" : role
    }

    /// The name compared when an element is checked again before acting:
    /// title, description, placeholder and identifier, never the value.
    public static func snapshotName(title: String, label: String, placeholder: String, identifier: String) -> String {
        [title, label, placeholder, identifier].joined(separator: "\u{1F}")
    }

    /// Walks the app under `root`. `only`: walk nothing but the open
    /// containers of these layers (for the system dialog of another app).
    public static func collect<N: AXTreeNode>(
        root: N, mapping: Mapping, limits: ElementWalkLimits = ElementWalkLimits(), only: Set<Layer>? = nil,
        now: () -> Double
    ) -> ElementWalkResult<N> {
        let deadline = now() + limits.budget
        if case .unanswered = root.fields() { return ElementWalkResult(found: [], visited: 1, stop: .notResponding) }
        let windows = only == nil ? root.allWindows : []
        var transient = transientRoots(root, windows: only == nil ? windows : root.allWindows)
        if let only { transient = transient.filter { only.contains($0.layer) } }

        typealias Item = WalkItem<N>
        var stack: [Item] = windows.map { Item(node: $0, ancestor: "", dialog: "", layer: nil, isRoot: false, traits: .init()) }
        // An open container starts with the dialog text of the dialog it sits
        // in (a popover in a "Delete account?" dialog window), as it would
        // have had walked from its window.
        stack += transient.reversed().map {
            Item(
                node: $0.node, ancestor: "", dialog: ElementContext.inheritedDialogText($0.node), layer: $0.layer,
                isRoot: true, traits: .init())
        }
        var out: [WalkedElement<N>] = []
        var seen = 0
        var unanswered = 0
        var stop: WalkStop?
        let display = mapping.display
        walk: while let item = stack.popLast() {
            if seen >= limits.maxNodes {
                stop = .nodeCap
                break
            }
            if out.count >= limits.collect {
                stop = .collectCap
                break
            }
            if now() >= deadline {
                stop = .timeBudget
                break
            }
            seen += 1
            let n = item.node
            // An open container is walked once, from its own entry.
            if !item.isRoot, transient.contains(where: { $0.node.same(as: n) }) { continue }
            let f: AXFields<N>
            switch n.fields() {
            case .value(let v):
                f = v
                unanswered = 0
            case .gone:
                unanswered = 0
                continue
            case .unanswered:
                unanswered += 1
                if unanswered >= limits.maxUnanswered {
                    stop = .notResponding
                    break walk
                }
                continue
            }
            let role = f.role, subrole = f.subrole
            // A password field: never listed, its value never read, nothing under it walked.
            if ElementContext.isSecure(role: role, subrole: subrole) { continue }
            let layer = ElementContext.layer(role: role, subrole: subrole) ?? item.layer
            let title = f.title, label = f.label
            if roles.contains(role), let fr = f.frame, fr.width > 1, fr.height > 1,
                let p0 = mapping.toShot(fr.minX, fr.minY),
                let p1 = mapping.toShot(
                    min(fr.maxX, display.x + display.widthPt - 0.5), min(fr.maxY, display.y + display.heightPt - 0.5))
            {
                let d = n.details()
                let help = String(d.help.prefix(ElementContext.nameLimit))
                let value = String((n.value ?? "").prefix(valueLimit))
                let named = !(title.isEmpty && label.isEmpty && d.identifier.isEmpty && d.placeholder.isEmpty && value.isEmpty)
                if named
                    || ElementContext.listsUnnamed(pressable: pressRoles.contains(role), help: help, ancestor: item.ancestor)
                {
                    let unnamed = title.isEmpty && label.isEmpty && d.placeholder.isEmpty && help.isEmpty && d.identifier.isEmpty
                    let info = UIElementInfo(
                        id: 0, role: reportedRole(role: role, subrole: subrole), subrole: subrole.nilIfEmpty,
                        title: title.nilIfEmpty, label: label.nilIfEmpty, placeholder: d.placeholder.nilIfEmpty,
                        help: help.nilIfEmpty, identifier: d.identifier.nilIfEmpty, value: value.nilIfEmpty,
                        ancestor: unnamed ? item.ancestor.nilIfEmpty : nil, dialog: item.dialog.nilIfEmpty, layer: layer,
                        rect: PixelRect(x: p0.x, y: p0.y, width: max(1, p1.x - p0.x), height: max(1, p1.y - p0.y)),
                        enabled: d.enabled)
                    let snapshot = ElementSnapshot(
                        role: role,
                        name: snapshotName(title: title, label: label, placeholder: d.placeholder, identifier: d.identifier),
                        frame: [Double(fr.minX), Double(fr.minY), Double(fr.width), Double(fr.height)],
                        enabled: d.enabled, pid: n.pid)
                    out.append(WalkedElement(node: n, info: info, snapshot: snapshot, traits: item.traits))
                }
            }
            // Text fields rarely hold more actionable children.
            if !textRoles.contains(role) {
                let own = title.isEmpty ? label : title
                let childAncestor = ElementContext.ancestor(role: role, ownName: own, inherited: item.ancestor)
                let childDialog =
                    ElementContext.isDialog(role: role, subrole: subrole, title: own)
                    ? ElementContext.dialogText(of: n, title: own) : item.dialog
                var traits = item.traits
                if role == "AXWebArea" { traits.inWebArea = true }
                if role == "AXToolbar" { traits.inToolbar = true }
                stack.append(
                    contentsOf: f.children.reversed().map {
                        Item(node: $0, ancestor: childAncestor, dialog: childDialog, layer: layer, isRoot: false, traits: traits)
                    })
            }
        }
        return ElementWalkResult(found: out, visited: seen, stop: stop)
    }

    /// The app's open menus, popovers, sheets and dialogs, found cheaply (a
    /// few attribute reads, no tree walk): dialog windows, sheets and
    /// popovers directly in a window, menus and popovers hanging off the app
    /// (context and pop-up menus), the open menu of the menu bar, and the
    /// container the focused element sits in. Closed menus have no frame and
    /// are left out. Never another app: everything comes from `root`.
    static func transientRoots<N: AXTreeNode>(_ root: N, windows: [N]) -> [(node: N, layer: Layer)] {
        var out: [(node: N, layer: Layer)] = []
        func add(_ n: N) {
            guard case .value(let f) = n.fields(), !ElementContext.isSecure(role: f.role, subrole: f.subrole),
                let layer = ElementContext.layer(role: f.role, subrole: f.subrole),
                let fr = f.frame, fr.width > 1, fr.height > 1
            else { return }
            if out.contains(where: { $0.node.same(as: n) }) { return }
            out.append((n, layer))
        }
        root.children.forEach(add)  // context and pop-up menus
        for w in windows {
            add(w)  // a dialog or alert window
            w.children.forEach(add)  // its sheet or popover
        }
        // An open menu bar menu hangs off its selected item.
        for item in root.menuBarItems where item.isSelected { item.children.forEach(add) }
        // Focus sits in what just opened (a menu item, a popover's field).
        var p = root.focused
        for _ in 0..<16 {
            guard let n = p else { break }
            let role = n.role
            if ElementContext.layer(role: role, subrole: n.subrole) != nil {
                add(n)
                break
            }
            if role == "AXApplication" || role == "AXWindow" { break }
            p = n.parent
        }
        return out
    }
}

/// The focused element of an app, for the safety rules (is Return in a
/// search field, an address bar, a chat box?). Never its value.
public struct FocusedElement: Sendable, Equatable {
    /// The reported role (`ElementWalk.reportedRole`); `AXSecureTextField`
    /// for any password field, whatever role it reports.
    public var role: String
    public var subrole: String
    /// Its own name (title, description, placeholder, help), else that of
    /// its nearest named ancestor below the window.
    public var name: String
    public var identifier: String
    /// Title and text of the dialog or sheet it sits in; "" when none.
    public var dialog: String
    public var traits: ElementTraits

    public init(
        role: String, subrole: String = "", name: String = "", identifier: String = "", dialog: String = "",
        traits: ElementTraits = ElementTraits()
    ) {
        self.role = role
        self.subrole = subrole
        self.name = name
        self.identifier = identifier
        self.dialog = dialog
        self.traits = traits
    }

    public var isSecure: Bool { role == "AXSecureTextField" }
}

extension ElementWalk {
    /// The app's focused element, as Freefall's `AXSearch.focus` reads it,
    /// plus where it sits (web page, toolbar). Walks up at most `maxDepth`
    /// ancestors, to the window. nil when nothing has focus or the app does
    /// not answer.
    public static func focus<N: AXTreeNode>(root: N, maxDepth: Int = 32) -> FocusedElement? {
        guard let node = root.focused ?? focusedTextInput(root), case .value(let f) = node.fields() else { return nil }
        let secure = ElementContext.isSecure(role: f.role, subrole: f.subrole)
        let d = node.details()
        var out = FocusedElement(
            role: secure ? "AXSecureTextField" : reportedRole(role: f.role, subrole: f.subrole), subrole: f.subrole,
            name: ElementContext.name(title: f.title, label: f.label, placeholder: d.placeholder, help: d.help),
            identifier: d.identifier)
        var p = node.parent
        var depth = 0
        while let n = p, depth < maxDepth {
            depth += 1
            guard case .value(let a) = n.fields(), a.role != "AXApplication" else { break }
            let own = a.title.isEmpty ? a.label : a.title
            if out.name.isEmpty, a.role != "AXWindow", !own.isEmpty {
                out.name = ElementContext.name(title: own, label: "", placeholder: "", help: "")
            }
            if out.dialog.isEmpty, ElementContext.isDialog(role: a.role, subrole: a.subrole, title: own) {
                out.dialog = ElementContext.dialogText(of: n, title: own)
            }
            if a.role == "AXWebArea" { out.traits.inWebArea = true }
            if a.role == "AXToolbar" { out.traits.inToolbar = true }
            if a.role == "AXWindow" { break }
            p = n.parent
        }
        return out
    }
}

extension ElementWalk {
    /// Roles whose own AXFocused flag the fallback below reads.
    static let textInputRoles: Set<String> = [
        "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXSecureTextField",
    ]

    /// The focused text input of the app's focused window, found by its
    /// own AXFocused flag, for an app that names no focused element.
    ///
    /// A web view in an app that is not in front answers nothing for the
    /// focused element, even right after a field in its page was focused,
    /// while the field itself still says it has the focus. Only text inputs
    /// are looked for: a focus this misses stays unknown, and unknown focus
    /// is treated with the most care. At most `maxNodes` elements are read.
    static func focusedTextInput<N: AXTreeNode>(_ root: N, maxNodes: Int = 600) -> N? {
        guard let window = root.focusedWindow else { return nil }
        var queue = [window]
        var read = 0
        while !queue.isEmpty, read < maxNodes {
            let node = queue.removeFirst()
            read += 1
            guard case .value(let f) = node.fields() else { continue }
            if textInputRoles.contains(f.role) {
                if node.hasFocus { return node }
                continue
            }
            queue.append(contentsOf: f.children)
        }
        return nil
    }
}

/// One node waiting to be walked, with what it inherits from above.
struct WalkItem<N> {
    var node: N
    var ancestor: String
    var dialog: String
    var layer: Layer?
    /// True only for an open container's own entry.
    var isRoot: Bool
    var traits: ElementTraits
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
