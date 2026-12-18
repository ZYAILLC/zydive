// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import AppKit
import ApplicationServices

/// One accessibility element of another app, read fail-soft: every read
/// returns nil, "" or a default instead of throwing.
///
/// Each node carries its own messaging timeout (`timeout`, 0.08 s): an app
/// that hangs costs at most that per element read, never the 6 s system
/// default. Children inherit it because every node the reader creates goes
/// through `init`.
///
/// `@unchecked Sendable`: an `AXUIElement` is an immutable reference to an
/// element in another process; the accessibility API accepts it from any
/// thread. The reader only uses nodes on its own serial queue (`AXWorker`).
public struct AXNode: @unchecked Sendable {
    /// Seconds one accessibility request may take before it counts as unanswered.
    public static let timeout: Float = 0.08

    public let element: AXUIElement

    public init(_ element: AXUIElement, timeout: Float = AXNode.timeout) {
        AXUIElementSetMessagingTimeout(element, timeout)
        self.element = element
    }

    public static func application(pid: pid_t) -> AXNode { AXNode(AXUIElementCreateApplication(pid)) }

    // MARK: single attributes

    public func attr(_ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    /// The raw error of one read, for telling "no such attribute" from "the app did not answer".
    public func read(_ name: String) -> (AXError, CFTypeRef?) {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return (err, value)
    }

    public func string(_ name: String) -> String? { Self.text(attr(name)) }

    static func text(_ v: CFTypeRef?) -> String? {
        guard let v else { return nil }
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }

    public var role: String { string(kAXRoleAttribute) ?? "" }
    public var subrole: String { string(kAXSubroleAttribute) ?? "" }
    public var title: String { string(kAXTitleAttribute) ?? "" }
    public var identifier: String { string(kAXIdentifierAttribute) ?? "" }
    public var label: String { string(kAXDescriptionAttribute) ?? "" }
    public var placeholder: String { string(kAXPlaceholderValueAttribute) ?? "" }
    public var help: String { string(kAXHelpAttribute) ?? "" }
    public var value: String? { string(kAXValueAttribute) }
    public var enabled: Bool { (attr(kAXEnabledAttribute) as? Bool) ?? true }
    public var isSelected: Bool { (attr(kAXSelectedAttribute) as? Bool) ?? false }

    public var pid: pid_t {
        var p: pid_t = 0
        AXUIElementGetPid(element, &p)
        return p
    }

    public var children: [AXNode] { Self.nodes(attr(kAXChildrenAttribute)) }

    public var parent: AXNode? { node(kAXParentAttribute) }

    public var focused: AXNode? { node(kAXFocusedUIElementAttribute) }

    public var focusedWindow: AXNode? { node(kAXFocusedWindowAttribute) }

    /// AXFocused of this element itself.
    public var hasFocus: Bool { (attr(kAXFocusedAttribute) as? Bool) ?? false }

    public var windows: [AXNode] { Self.nodes(attr(kAXWindowsAttribute)) }

    public func node(_ name: String) -> AXNode? { Self.node(attr(name)) }

    static func node(_ v: CFTypeRef?) -> AXNode? {
        guard let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return AXNode(unsafeDowncast(v, to: AXUIElement.self))
    }

    static func nodes(_ v: CFTypeRef?) -> [AXNode] {
        guard let arr = v as? [AXUIElement] else { return [] }
        return arr.map { AXNode($0) }
    }

    /// Every window we can reach. `AXWindows` can come back empty (for
    /// example while the app's windows sit on another Space), so also try the
    /// main and focused window, the focused element's window, and window children.
    public var allWindows: [AXNode] {
        var out = windows
        let focus = focused
        let extra = [
            node(kAXMainWindowAttribute), node(kAXFocusedWindowAttribute), focus?.node(kAXWindowAttribute),
            focus.flatMap { $0.role == kAXWindowRole ? $0 : nil },
        ]
        for case let w? in extra where !out.contains(where: { $0.same(as: w) }) { out.append(w) }
        for c in children where c.role == kAXWindowRole && !out.contains(where: { $0.same(as: c) }) { out.append(c) }
        return out
    }

    /// The items of the app's menu bar (each one's children are its open menu).
    public var menuBarItems: [AXNode] { node(kAXMenuBarAttribute)?.children ?? [] }

    /// Frame in Quartz global points (top-left origin).
    public var frame: CGRect? { Self.frame(position: attr(kAXPositionAttribute), size: attr(kAXSizeAttribute)) }

    static func frame(position p: CFTypeRef?, size s: CFTypeRef?) -> CGRect? {
        guard let p, let s, CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else {
            return nil
        }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(unsafeDowncast(p, to: AXValue.self), .cgPoint, &point),
            AXValueGetValue(unsafeDowncast(s, to: AXValue.self), .cgSize, &size)
        else { return nil }
        return CGRect(origin: point, size: size)
    }

    public func same(as other: AXNode) -> Bool { CFEqual(element, other.element) }

    @discardableResult
    public func perform(_ action: String) -> AXError {
        AXUIElementPerformAction(element, action as CFString)
    }

    @discardableResult
    public func set(_ name: String, _ value: CFTypeRef) -> AXError {
        AXUIElementSetAttributeValue(element, name as CFString, value)
    }

    // MARK: batched reads

    /// Several attributes in one request (one round trip to the app instead
    /// of one per attribute). A missing attribute comes back as nil.
    func values(_ names: [String]) -> (AXError, [CFTypeRef?]) {
        var raw: CFArray?
        let err = AXUIElementCopyMultipleAttributeValues(
            element, names as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &raw)
        guard err == .success, let raw, CFArrayGetCount(raw) == names.count else {
            return (err == .success ? .failure : err, [])
        }
        return (
            .success,
            (0..<names.count).map { i in
                let v = unsafeBitCast(CFArrayGetValueAtIndex(raw, i), to: CFTypeRef.self)
                if CFGetTypeID(v) == AXValueGetTypeID(), AXValueGetType(unsafeDowncast(v, to: AXValue.self)) == .axError {
                    return nil
                }
                return CFGetTypeID(v) == CFNullGetTypeID() ? nil : v
            }
        )
    }

    static let fieldNames = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXPositionAttribute,
        kAXSizeAttribute, kAXChildrenAttribute,
    ]

    /// Role, names, frame and children: what the walk needs of every node.
    /// Never the value.
    public func fields() -> AXRead<AXFields<AXNode>> {
        let (err, v) = values(Self.fieldNames)
        switch err {
        case .success:
            return .value(
                AXFields(
                    role: Self.text(v[0]) ?? "", subrole: Self.text(v[1]) ?? "", title: Self.text(v[2]) ?? "",
                    label: Self.text(v[3]) ?? "", frame: Self.frame(position: v[4], size: v[5]),
                    children: Self.nodes(v[6])))
        case .cannotComplete: return .unanswered
        default: return .gone
        }
    }

    static let detailNames = [
        kAXIdentifierAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute, kAXEnabledAttribute,
    ]

    /// What only a listed element needs. The value is read separately, and
    /// only after the element was found not to be a password field.
    public func details() -> AXDetails {
        let (err, v) = values(Self.detailNames)
        guard err == .success else { return AXDetails() }
        return AXDetails(
            identifier: Self.text(v[0]) ?? "", placeholder: Self.text(v[1]) ?? "", help: Self.text(v[2]) ?? "",
            enabled: (v[3] as? Bool) ?? true)
    }
}

extension AXNode: ContextNode {}

/// The attributes the walk reads of every node.
public struct AXFields<Node> {
    public var role: String
    public var subrole: String
    public var title: String
    public var label: String
    /// Quartz global points; nil when the element has no position (a closed menu).
    public var frame: CGRect?
    public var children: [Node]

    public init(role: String, subrole: String = "", title: String = "", label: String = "", frame: CGRect?, children: [Node] = []) {
        self.role = role
        self.subrole = subrole
        self.title = title
        self.label = label
        self.frame = frame
        self.children = children
    }
}

/// The attributes read only for an element that is listed.
public struct AXDetails: Equatable, Sendable {
    public var identifier = ""
    public var placeholder = ""
    public var help = ""
    public var enabled = true

    public init(identifier: String = "", placeholder: String = "", help: String = "", enabled: Bool = true) {
        self.identifier = identifier
        self.placeholder = placeholder
        self.help = help
        self.enabled = enabled
    }
}
