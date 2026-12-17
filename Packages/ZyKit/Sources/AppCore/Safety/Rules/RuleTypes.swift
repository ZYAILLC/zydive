// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// An element as the rules read it: the target of an element command, the
/// element under a pixel click or the pointer, or the one with keyboard
/// focus. All of it comes from the target app: untrusted text.
public struct RuleElement: Hashable, Sendable {
    public var role: String?
    public var subrole: String?
    public var title: String?
    public var label: String?
    public var placeholder: String?
    public var help: String?
    public var identifier: String?
    /// The nearest named ancestor.
    public var ancestor: String?
    /// Title and text of the dialog, sheet or alert it sits in.
    public var dialog: String?
    public var layer: String?
    /// What the focus report says the element is in.
    public var context: String?

    public init(
        role: String? = nil, subrole: String? = nil, title: String? = nil, label: String? = nil,
        placeholder: String? = nil, help: String? = nil, identifier: String? = nil, ancestor: String? = nil,
        dialog: String? = nil, layer: String? = nil, context: String? = nil
    ) {
        self.role = role
        self.subrole = subrole
        self.title = title
        self.label = label
        self.placeholder = placeholder
        self.help = help
        self.identifier = identifier
        self.ancestor = ancestor
        self.dialog = dialog
        self.layer = layer
        self.context = context
    }

    public init(_ e: UIElementInfo) {
        self.init(
            role: e.role, subrole: e.subrole, title: e.title, label: e.label, placeholder: e.placeholder,
            help: e.help, identifier: e.identifier, ancestor: e.ancestor, dialog: e.dialog, layer: e.layer?.rawValue)
    }

    private static func stripped(_ s: String?) -> String? {
        guard let s else { return nil }
        let t = Py.strip(s.unicodeScalars)
        return t.isEmpty ? nil : t.string
    }

    /// Every name it goes by: title, label, placeholder, help and id, and
    /// the nearest named ancestor when it has no name of its own.
    public var names: [String] {
        let own = [title, label, placeholder, help, identifier].compactMap(Self.stripped)
        if own.isEmpty, let a = Self.stripped(ancestor) { return [a] }
        return own
    }

    /// Its visible name: title, label, placeholder, help, then id; or "".
    public var name: String {
        [title, label, placeholder, help, identifier].lazy.compactMap(Self.stripped).first ?? ""
    }

    /// The dialog text, stripped, or "".
    public var dialogText: String { Self.stripped(dialog) ?? "" }

    /// `AXButton` -> `button`.
    var roleWord: String {
        let r = (role ?? "").scalars
        let bare = r.starts(with: ["A", "X"]) ? Array(r.dropFirst(2)) : r
        let lower = Py.lower(bare)
        return lower.isEmpty ? "element" : lower.string
    }

    /// `button "Send"`; an unnamed element by its nearest named ancestor
    /// (`button in "Message actions"`). Names capped at 80 characters.
    public var describe: String {
        let n = name
        if !n.isEmpty { return "\(roleWord) \(RuleText.quote(n.prefixScalars(80)))" }
        if let a = Self.stripped(ancestor) { return "\(roleWord) in \(RuleText.quote(a.prefixScalars(80)))" }
        return roleWord
    }

    /// Its names and what is around it: the nearest named ancestor, the
    /// dialog, layer or focus context it sits in.
    var surroundings: [String] {
        names + [ancestor, dialog, layer, context].compactMap(Self.stripped)
    }
}

/// One command as the rules read it, in Freefall's terms: a verb (`press`,
/// `type`, `el_press`, `el_type`, `hold`, `release`, ...) and the arguments
/// the rules look at.
public struct RuleCommand: Sendable {
    public var verb: String
    /// `type` and `el_type`.
    public var text: String?
    /// `press`: the keys pressed together, canonical names.
    public var keys: [String]?
    /// `hold` and `release`: one key, `mouse`, or `all` (release).
    public var key: String?
    /// `hold` and `release`: the key is a modifier.
    public var modifier: Bool?
    /// The element of an element command (`el_press`, `el_type`, `el_focus`).
    public var element: RuleElement?

    public init(
        verb: String, text: String? = nil, keys: [String]? = nil, key: String? = nil, modifier: Bool? = nil,
        element: RuleElement? = nil
    ) {
        self.verb = verb
        self.text = text
        self.keys = keys
        self.key = key
        self.modifier = modifier
        self.element = element
    }

    /// A parsed command, with the element its `#N` stands for (from the
    /// element table it was planned on).
    public init(_ command: Command, element: UIElementInfo? = nil) {
        let (verb, args) = command.wire
        func string(_ k: String) -> String? {
            if case .string(let s)? = args[k] { return s }
            return nil
        }
        var keys: [String]?
        if case .list(let l)? = args["keys"] {
            keys = l.compactMap { if case .string(let s) = $0 { s } else { nil } }
        }
        var modifier: Bool?
        if case .bool(let b)? = args["modifier"] { modifier = b }
        let elementVerb = ["el_press", "el_type", "el_focus"].contains(verb)
        self.init(
            verb: verb, text: verb == "type" || verb == "el_type" ? string("text") : nil, keys: keys,
            key: string("key"), modifier: modifier, element: elementVerb ? element.map(RuleElement.init) : nil)
    }

    /// `type` or `el_type`.
    var types: Bool { verb == "type" || verb == "el_type" }
}

/// What a rule decided.
public enum RuleAction: String, Hashable, Sendable {
    case allow, confirm, deny
}

/// Which rule decided, for the safety policy to turn into a typed reason.
public enum RuleID: Hashable, Sendable {
    case dangerousShellText
    case agentWithChecksOff
    case startsAgent
    case escapedText
    case multilineText
    case deleteCombo
    case closeCombo
    case sendCombo
    case typedLineTooLong
    case fastPath
    case fastPathWithdrawn
    case targetName
    case unknownFocus
    case returnMaySend
    case noRiskScore
    case riskScore
    case confirmationsOff
}

/// A verdict of the rule layer. `reason` is Freefall's wording (English,
/// for logs and the parity data); it is never shown to the user as is.
public struct RuleVerdict: Hashable, Sendable {
    public var action: RuleAction
    public var reason: String
    public var rule: RuleID?
    /// The risk score 0...1, when one was given.
    public var risk: Double?
    /// Allowed by the fast path, without a judge call.
    public var fast: Bool

    public init(_ action: RuleAction, _ reason: String = "", rule: RuleID? = nil, risk: Double? = nil, fast: Bool = false) {
        self.action = action
        self.reason = reason
        self.rule = rule
        self.risk = risk
        self.fast = fast
    }
}

enum RuleText {
    /// Double-quoted, with backslash, quote, line feed and tab escaped.
    static func quote(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        out.append("\"")
        for c in text.unicodeScalars {
            switch c {
            case "\\": out.append(contentsOf: "\\\\".unicodeScalars)
            case "\"": out.append(contentsOf: "\\\"".unicodeScalars)
            case "\n": out.append(contentsOf: "\\n".unicodeScalars)
            case "\t": out.append(contentsOf: "\\t".unicodeScalars)
            default: out.append(c)
            }
        }
        out.append("\"")
        return String(out)
    }
}

extension String {
    /// The first `n` Unicode scalars.
    func prefixScalars(_ n: Int) -> String {
        var out = String.UnicodeScalarView()
        out.append(contentsOf: unicodeScalars.prefix(n))
        return String(out)
    }
}
