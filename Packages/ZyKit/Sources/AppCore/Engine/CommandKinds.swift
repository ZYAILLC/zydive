// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// How the task loop and the runner treat each command.
extension Command {
    /// Goes to the input backend (mouse, keyboard, accessibility, Launch
    /// Services, the clipboard).
    var usesInput: Bool {
        switch self {
        case .move, .click, .double, .drag, .scroll, .type, .press, .hold, .release, .releaseAll, .holdMouse,
            .releaseMouse, .open, .copy, .pressElement, .typeElement, .focusElement:
            true
        default: false
        }
    }

    /// Changes what is on screen: counted against the per-round limit, and
    /// checked for a visible reaction. Drawing is not counted.
    var changesScreen: Bool {
        switch self {
        case .click, .double, .drag, .type, .press, .hold, .scroll, .open, .copy, .pressElement, .typeElement,
            .focusElement:
            true
        default: false
        }
    }

    /// Lines the model writes for itself or the user: handled by the loop,
    /// never sent anywhere.
    var isMeta: Bool {
        switch self {
        case .say, .note, .done, .task, .plan, .ask, .inspect: true
        default: false
        }
    }

    /// Sends keys to the app with keyboard focus. A release is left out:
    /// letting go must always work.
    var sendsKeys: Bool {
        switch self {
        case .type, .press, .typeElement, .hold: true
        default: false
        }
    }

    /// Lets go of keys or mouse buttons: always allowed to run.
    var letsGo: Bool {
        switch self {
        case .release, .releaseAll, .releaseMouse: true
        default: false
        }
    }

    /// After this line the keyboard focus may be somewhere else.
    var movesFocus: Bool {
        switch self {
        case .focusElement, .typeElement, .pressElement, .click, .double, .drag, .open, .type, .releaseAll: true
        case .hold(let key), .release(let key): !Keys.isModifier(key)
        case .press(let keys): !keys.allSatisfy(Keys.isModifier)
        default: false
        }
    }

    /// After this line the element a `focus #N` or `press #N` of the round
    /// focused may no longer have the focus: everything that may move it,
    /// except typing plain text (no Tab or line break) into it.
    var mayLeaveFocus: Bool {
        if case .type(let text) = self {
            return text.unicodeScalars.contains { $0 == "\t" || $0 == "\n" || $0 == "\r" }
        }
        // Select all (cmd+a) selects the field's text; the focus stays in
        // the field, so typing after it is still typing into that field
        // (the gate reads the focus again before it allows the typing).
        if case .press(let keys) = self, Self.isSelectAll(keys) { return false }
        return movesFocus
    }

    static func isSelectAll(_ keys: [String]) -> Bool {
        let k = keys.map { $0.lowercased() }
        let mods = k.filter(Keys.isModifier)
        return k.filter { !Keys.isModifier($0) } == ["a"] && !mods.isEmpty
            && mods.allSatisfy { $0 == "cmd" || $0 == "rightcmd" }
    }

    /// The safety check of this line reads the focused element.
    var readsFocus: Bool {
        switch self {
        case .type, .press, .hold: true
        default: false
        }
    }

    /// The screenshot point the command acts at, for the stale-frame check.
    var actionPoint: (x: Int, y: Int)? {
        switch self {
        case .move(let x, let y), .click(let x, let y, _, _), .double(let x, let y), .drag(let x, let y, _, _),
            .scroll(let x, let y, _, _):
            (x, y)
        default: nil
        }
    }

    /// A click or a Return: the loop tells the model when nothing changed after it.
    var expectsReaction: Bool {
        switch self {
        case .click, .double, .pressElement: true
        case .press(let keys): keys.contains("return") || keys.contains("enter")
        default: false
        }
    }

    /// Presses Return or Enter (a form may be submitted).
    var pressesReturn: Bool {
        if case .press(let keys) = self { return keys.contains("return") || keys.contains("enter") }
        return false
    }

    /// The wire verb, for logs and timings.
    var verb: String { wire.verb }
}
