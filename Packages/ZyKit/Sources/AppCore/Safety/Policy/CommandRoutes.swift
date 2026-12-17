import Foundation

/// Where each command goes once steps 1 to 4 let it through. A command whose
/// verb is not registered here goes to the judge (step 7): a new command is
/// never allowed by default.
public enum CommandRoute: Hashable, Sendable {
    /// Allowed: it changes nothing the user cannot see or undo.
    case allow
    /// `press`: safe keys and combos (with the keys held) are allowed,
    /// anything else asks the judge.
    case pressKeys
    /// `hold`: a modifier is allowed (later keys are checked as the
    /// combination); any other key or the mouse asks the judge.
    case hold
    /// `press #N`, `focus #N`: the fast lane or the clear-target step, else the judge.
    case elementPressOrFocus
    /// `type #N`: the fast lane, else the judge.
    case elementType
    /// `type` without `#N`: the judge, unless this round's `focus #N` or
    /// `press #N` gave the focus (then like `type #N`).
    case typeFocused
    /// `click`, `double` at a point: the clear-target step, else the judge.
    case pointClick
    /// `open`: an app or folder is allowed; a link once it passed the
    /// new-site check (step 4).
    case open
    /// Always the judge.
    case judge

    /// The command table by wire verb. `release` is deliberately missing:
    /// `release mouse` fires a held button and `release KEY` is not listed
    /// as safe, so both take the default (the judge).
    public static let table: [String: CommandRoute] = [
        "move": .allow, "scroll": .allow, "wait": .allow, "inspect": .allow, "say": .allow, "note": .allow,
        "task": .allow, "plan": .allow, "ask": .allow, "done": .allow, "copy": .allow,
        "press": .pressKeys,
        "hold": .hold,
        "drag": .judge,
        "el_press": .elementPressOrFocus, "el_focus": .elementPressOrFocus,
        "el_type": .elementType,
        "type": .typeFocused,
        "click": .pointClick, "double": .pointClick,
        "open": .open,
    ]

    /// The route for a line. Drawing and pointing lines (shown on the
    /// overlay, never acting) are allowed; unregistered verbs go to the judge.
    public static func route(verb: String, command: Command?) -> CommandRoute {
        if command?.isShow == true { return .allow }
        return table[verb] ?? .judge
    }

    /// Lines explain mode lets through: talking, noting, asking, waiting,
    /// looking closer, and drawing.
    static let explainVerbs: Set<String> = ["say", "done", "note", "task", "plan", "ask", "wait", "inspect"]

    static func allowedInExplainMode(verb: String, command: Command?) -> Bool {
        command?.isShow == true || explainVerbs.contains(verb)
    }

    /// Whether the keys down together (pressed plus held) are navigation
    /// keys alone or a combo from the safe list, as the ported rules define
    /// them.
    static func safeKeys(_ down: Set<KeyName>) -> Bool {
        !down.isEmpty && (down.isSubset(of: GateRules.safeKeys) || GateRules.safeCombos.contains(down))
    }
}
