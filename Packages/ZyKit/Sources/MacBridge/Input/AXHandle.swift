// Portions derived from Freefall (MIT). See NOTICE.
import AppKit
import ApplicationServices

/// The outcome of an accessibility write or action, as far as the input
/// path needs it.
public enum AXOutcome: Equatable, Sendable {
    /// The app reported success.
    case done
    /// The app refused or does not support it; nothing happened.
    case refused
    /// No answer in time (`kAXErrorCannotComplete`): it may or may not have
    /// happened. Never retried another way, so nothing happens twice.
    case ambiguous

    init(_ error: AXError) {
        switch error {
        case .success: self = .done
        case .cannotComplete: self = .ambiguous
        default: self = .refused
        }
    }
}

/// One accessibility element as the input path uses it. `AXHandle` is the
/// real one; tests drive the input path with fake element trees.
///
/// Reads return empty values or nil instead of throwing. Used only on the
/// input queue.
protocol AXInputNode {
    var role: String { get }
    var subrole: String { get }
    var title: String { get }
    var identifier: String { get }
    /// AXDescription, the label of controls without a title.
    var label: String { get }
    var placeholder: String { get }
    var enabled: Bool { get }
    var pid: pid_t { get }
    var parent: (any AXInputNode)? { get }
    var focused: (any AXInputNode)? { get }
    var children: [any AXInputNode] { get }
    var windows: [any AXInputNode] { get }
    /// Frame in Quartz global points.
    var frame: CGRect? { get }
    var actions: [String] { get }
    /// The vertical and horizontal scroll bar values (0...1) when this
    /// element is a scroll area, else nil.
    var scrollBars: (v: Double?, h: Double?)? { get }
    /// AXSelectedTextRange.
    var selectedRange: NSRange? { get }

    /// The raw AXValue as text. Callers go through `value`, which never
    /// reads a password field.
    func readValue() -> String?
    func isSettable(_ name: String) -> Bool
    func perform(_ action: String) -> AXOutcome
    func setFocused() -> AXOutcome
    /// Sets AXSelected. On a table or outline row this selects that row
    /// alone, as a click on it does.
    func select() -> AXOutcome
    /// Writes a text attribute (AXSelectedText, AXValue).
    func setText(_ name: String, _ text: String) -> AXOutcome
    func setSelectedRange(_ range: NSRange) -> AXOutcome
    /// Whether both name the same element.
    func same(_ other: any AXInputNode) -> Bool
    /// Hit test. Asked of the application element, the app itself answers,
    /// so this works while other windows cover the point.
    func element(at point: CGPoint) -> (any AXInputNode)?
}

enum AXRoles {
    static let text: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXSecureTextField"]
    static let press: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXMenuItem", "AXMenuButton", "AXPopUpButton",
        "AXLink", "AXDisclosureTriangle", "AXMenuBarItem", "AXTab",
    ]
    /// Rows of tables and outlines: a click on one selects it.
    static let rows: Set<String> = ["AXRow"]
    static let containers: Set<String> = [
        "AXApplication", "AXWindow", "AXGroup", "AXScrollArea", "AXSplitGroup", "AXLayoutArea",
    ]

    /// A password field (NSSecureTextField reports role AXTextField with
    /// subrole AXSecureTextField).
    static func isSecure(role: String, subrole: String) -> Bool {
        role == "AXSecureTextField" || subrole == "AXSecureTextField"
    }
}

extension AXInputNode {
    var isText: Bool { AXRoles.text.contains(role) }

    /// A password field. Its value is never read.
    var isSecure: Bool { AXRoles.isSecure(role: role, subrole: subrole) }

    /// The value; nil for a password field, whatever the app would answer.
    var value: String? { isSecure ? nil : readValue() }

    /// Hit test with a fallback: when the app answers with a container (or
    /// not at all), walk its windows for the smallest element whose frame
    /// holds the point.
    func elementOrDeepest(at p: CGPoint) -> (any AXInputNode)? {
        // Inactive apps can answer with an element that does not hold the
        // point (often their menu bar); ignore such hits.
        let hit = element(at: p).flatMap { h -> (any AXInputNode)? in
            if h.role == "AXApplication" { return h }
            return (h.frame?.contains(p) ?? false) ? h : nil
        }
        if let h = hit, !AXRoles.containers.contains(h.role) { return h }
        var best: (node: any AXInputNode, area: CGFloat)?
        let roots = hit.map { $0.role == "AXApplication" ? windows : [$0] } ?? windows
        var stack = roots.filter { $0.frame?.contains(p) ?? false }
        var seen = 0
        while let n = stack.popLast(), seen < 3000 {
            seen += 1
            guard let f = n.frame, f.contains(p) else { continue }
            let area = f.width * f.height
            if best.map({ area <= $0.area }) ?? true { best = (n, area) }
            stack.append(contentsOf: n.children)
        }
        return best?.node
    }

    /// The scroll bar values of the scroll area holding this element, for
    /// checking that a scroll moved anything.
    var scrollPosition: (v: Double?, h: Double?)? {
        var n: (any AXInputNode)? = self
        for _ in 0..<8 {
            guard let cur = n else { return nil }
            if cur.role == "AXScrollArea" { return cur.scrollBars }
            n = cur.parent
        }
        return nil
    }
}

/// The real accessibility element.
struct AXHandle: AXInputNode {
    let element: AXUIElement

    /// Seconds an action or write may take before it counts as ambiguous.
    static let messagingTimeout: Float = 0.25

    init(_ element: AXUIElement) { self.element = element }

    static func application(pid: pid_t) -> AXHandle {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, messagingTimeout)
        return AXHandle(app)
    }

    func attr(_ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    func string(_ name: String) -> String? {
        guard let v = attr(name) else { return nil }
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }

    private func handle(_ name: String) -> AXHandle? {
        guard let v = attr(name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return AXHandle(unsafeDowncast(v, to: AXUIElement.self))
    }

    var role: String { string(kAXRoleAttribute) ?? "" }
    var subrole: String { string(kAXSubroleAttribute) ?? "" }
    var title: String { string(kAXTitleAttribute) ?? "" }
    var identifier: String { string(kAXIdentifierAttribute) ?? "" }
    var label: String { string(kAXDescriptionAttribute) ?? "" }
    var placeholder: String { string(kAXPlaceholderValueAttribute) ?? "" }
    var enabled: Bool { (attr(kAXEnabledAttribute) as? Bool) ?? true }

    func readValue() -> String? { string(kAXValueAttribute) }

    var pid: pid_t {
        var p: pid_t = 0
        AXUIElementGetPid(element, &p)
        return p
    }

    var parent: (any AXInputNode)? { handle(kAXParentAttribute) }
    var focused: (any AXInputNode)? { handle(kAXFocusedUIElementAttribute) }

    var children: [any AXInputNode] {
        guard let arr = attr(kAXChildrenAttribute) as? [AXUIElement] else { return [] }
        return arr.map(AXHandle.init)
    }

    var windows: [any AXInputNode] {
        guard let arr = attr(kAXWindowsAttribute) as? [AXUIElement] else { return [] }
        return arr.map(AXHandle.init)
    }

    var frame: CGRect? {
        guard let p = attr(kAXPositionAttribute), let s = attr(kAXSizeAttribute),
            CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID()
        else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(unsafeDowncast(p, to: AXValue.self), .cgPoint, &point)
        AXValueGetValue(unsafeDowncast(s, to: AXValue.self), .cgSize, &size)
        return CGRect(origin: point, size: size)
    }

    var actions: [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success, let arr = names as? [String] else { return [] }
        return arr
    }

    var scrollBars: (v: Double?, h: Double?)? {
        guard role == "AXScrollArea" else { return nil }
        func bar(_ name: String) -> Double? {
            handle(name).flatMap { ($0.attr(kAXValueAttribute) as? NSNumber)?.doubleValue }
        }
        return (bar(kAXVerticalScrollBarAttribute), bar(kAXHorizontalScrollBarAttribute))
    }

    var selectedRange: NSRange? {
        guard let raw = attr(kAXSelectedTextRangeAttribute), CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var r = CFRange()
        guard AXValueGetValue(unsafeDowncast(raw, to: AXValue.self), .cfRange, &r) else { return nil }
        return NSRange(location: r.location, length: r.length)
    }

    func isSettable(_ name: String) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, name as CFString, &settable) == .success && settable.boolValue
    }

    func perform(_ action: String) -> AXOutcome {
        AXOutcome(AXUIElementPerformAction(element, action as CFString))
    }

    private func set(_ name: String, _ value: CFTypeRef) -> AXOutcome {
        AXOutcome(AXUIElementSetAttributeValue(element, name as CFString, value))
    }

    /// Focuses the element and makes its window the app's focused window.
    ///
    /// In an app that is not in front, AXFocused only moves the focus inside
    /// the element's own window: the app's focused window stays where it
    /// was, and so do keys sent to the app (Return would go to another
    /// window). Making the window main moves the app's focus there, as a
    /// click on the field would, without bringing the app to the front.
    func setFocused() -> AXOutcome {
        let outcome = set(kAXFocusedAttribute, kCFBooleanTrue)
        guard outcome == .done, let window = handle(kAXWindowAttribute), window.role == (kAXWindowRole as String)
        else { return outcome }
        let app = AXHandle.application(pid: pid)
        if let current = app.handle(kAXFocusedWindowAttribute), CFEqual(current.element, window.element) { return outcome }
        guard window.isSettable(kAXMainAttribute), window.set(kAXMainAttribute, kCFBooleanTrue) == .done else { return outcome }
        // The window brings back its own first responder: focus the element again.
        return set(kAXFocusedAttribute, kCFBooleanTrue)
    }

    func select() -> AXOutcome { set(kAXSelectedAttribute, kCFBooleanTrue) }

    func setText(_ name: String, _ text: String) -> AXOutcome { set(name, text as CFString) }

    func setSelectedRange(_ range: NSRange) -> AXOutcome {
        var r = CFRange(location: range.location, length: range.length)
        guard let value = AXValueCreate(.cfRange, &r) else { return .refused }
        return set(kAXSelectedTextRangeAttribute, value)
    }

    func same(_ other: any AXInputNode) -> Bool {
        guard let other = other as? AXHandle else { return false }
        return CFEqual(element, other.element)
    }

    func element(at point: CGPoint) -> (any AXInputNode)? {
        var out: AXUIElement?
        guard AXUIElementCopyElementAtPosition(element, Float(point.x), Float(point.y), &out) == .success, let e = out else {
            return nil
        }
        return AXHandle(e)
    }
}
