// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// Key names: the canonical names commands use, their aliases, `cmd+shift+t`
/// combos, and the macOS virtual key codes (ANSI layout) and modifier flags
/// the event planner posts.
///
/// Lookups compare Unicode scalars exactly. Swift's `String` equality would
/// also accept canonically equivalent text (U+037E GREEK QUESTION MARK equals
/// `;`), which is not a key name.
public enum Keys {
    /// Every canonical key name with its virtual key code, in Freefall's order.
    public static let table: [(name: String, code: UInt16)] = [
        ("a", 0), ("s", 1), ("d", 2), ("f", 3), ("h", 4), ("g", 5), ("z", 6), ("x", 7), ("c", 8), ("v", 9),
        ("b", 11), ("q", 12), ("w", 13), ("e", 14), ("r", 15), ("y", 16), ("t", 17), ("o", 31), ("u", 32),
        ("i", 34), ("p", 35), ("l", 37), ("j", 38), ("k", 40), ("n", 45), ("m", 46),
        ("1", 18), ("2", 19), ("3", 20), ("4", 21), ("6", 22), ("5", 23), ("9", 25), ("7", 26), ("8", 28), ("0", 29),
        ("=", 24), ("+", 24), ("-", 27), ("]", 30), ("[", 33), ("'", 39), (";", 41), ("\\", 42), (",", 43), ("/", 44),
        (".", 47), ("`", 50),
        ("return", 36), ("tab", 48), ("space", 49), ("delete", 51), ("escape", 53),
        ("forwarddelete", 117), ("home", 115), ("end", 119), ("pageup", 116), ("pagedown", 121),
        ("left", 123), ("right", 124), ("down", 125), ("up", 126), ("help", 114), ("capslock", 57),
        ("f1", 122), ("f2", 120), ("f3", 99), ("f4", 118), ("f5", 96), ("f6", 97), ("f7", 98), ("f8", 100),
        ("f9", 101), ("f10", 109), ("f11", 103), ("f12", 111),
        ("volumeup", 72), ("volumedown", 73), ("mute", 74),
        ("cmd", 55), ("shift", 56), ("option", 58), ("control", 59), ("fn", 63),
        ("rightcmd", 54), ("rightshift", 60), ("rightoption", 61), ("rightcontrol", 62),
    ]

    /// Alternative spellings and the canonical name they stand for.
    public static let aliases: [(alias: String, name: String)] = [
        ("command", "cmd"), ("meta", "cmd"), ("super", "cmd"), ("win", "cmd"), ("⌘", "cmd"),
        ("rightwin", "rightcmd"), ("rightalt", "rightoption"), ("rightctrl", "rightcontrol"),
        ("alt", "option"), ("opt", "option"), ("⌥", "option"),
        ("ctrl", "control"), ("ctl", "control"), ("⌃", "control"),
        ("⇧", "shift"),
        ("enter", "return"), ("ret", "return"), ("↩", "return"),
        ("esc", "escape"),
        ("backspace", "delete"), ("bksp", "delete"), ("del", "forwarddelete"),
        ("pgup", "pageup"), ("pgdn", "pagedown"), ("page_up", "pageup"), ("page_down", "pagedown"),
        ("arrowleft", "left"), ("arrowright", "right"), ("arrowup", "up"), ("arrowdown", "down"),
        ("spacebar", "space"), ("minus", "-"), ("equal", "="), ("equals", "="), ("comma", ","),
        ("period", "."), ("slash", "/"), ("backslash", "\\"), ("semicolon", ";"), ("quote", "'"),
        ("backtick", "`"), ("grave", "`"), ("plus", "+"),
    ]

    /// CGEventFlags bits of the modifier keys. A right-hand key sets the same
    /// bit as its left-hand twin.
    public static let modifierFlags: [(name: String, flag: UInt64)] = [
        ("shift", 0x0002_0000), ("control", 0x0004_0000), ("option", 0x0008_0000), ("cmd", 0x0010_0000),
        ("fn", 0x0080_0000),
        ("rightshift", 0x0002_0000), ("rightcontrol", 0x0004_0000), ("rightoption", 0x0008_0000),
        ("rightcmd", 0x0010_0000),
    ]

    public static let escapeKeyCode: UInt16 = 53

    // Exact (scalar) lookup tables.
    private static let codeByName: [ScalarKey: UInt16] = Dictionary(
        table.map { (ScalarKey($0.name), $0.code) }, uniquingKeysWith: { a, _ in a })
    private static let nameByAlias: [ScalarKey: String] = Dictionary(
        aliases.map { (ScalarKey($0.alias), $0.name) }, uniquingKeysWith: { a, _ in a })
    private static let flagByName: [ScalarKey: UInt64] = Dictionary(
        modifierFlags.map { (ScalarKey($0.name), $0.flag) }, uniquingKeysWith: { a, _ in a })

    /// The virtual key code of a canonical key name.
    public static func code(_ name: String) -> UInt16? { codeByName[ScalarKey(name)] }

    public static func isKey(_ name: String) -> Bool { code(name) != nil }

    public static func isModifier(_ name: String) -> Bool { flagByName[ScalarKey(name)] != nil }

    /// The modifier flag bits of these keys (other keys add nothing).
    public static func flags<S: Sequence>(for keys: S) -> UInt64 where S.Element == String {
        keys.reduce(0) { $0 | (flagByName[ScalarKey($1)] ?? 0) }
    }

    /// The canonical key name for `name` (trimmed, any case, alias), or nil.
    public static func normalize(_ name: String) -> String? {
        normalize(name.scalars).map(\.string)
    }

    static func normalize(_ name: Scalars) -> Scalars? {
        let k = Py.lower(Py.strip(name))
        if k.isEmpty { return nil }
        let key = ScalarKey(k)
        if k.count == 1, codeByName[key] != nil { return k }
        if let canonical = nameByAlias[key] { return canonical.scalars }
        return codeByName[key] != nil ? k : nil
    }

    /// `"cmd+shift+t"` -> `["cmd", "shift", "t"]`; nil if any key is unknown.
    public static func parseCombo(_ combo: String) -> [String]? {
        parseCombo(combo.scalars).map { $0.map(\.string) }
    }

    static func parseCombo(_ combo: Scalars) -> [Scalars]? {
        let text = Py.strip(combo)
        if text == ["+"] { return nil }
        let joined = text.filter { $0 != " " }
        var parts = joined.split(separator: "+", omittingEmptySubsequences: false).map { Array($0) }
        if parts.last?.isEmpty == true, text.count >= 2, text[text.count - 1] == "+", text[text.count - 2] == "+" {
            parts.removeLast(min(2, parts.count))
            parts.append(["+"])
        }
        var keys: [Scalars] = []
        for p in parts {
            if p.isEmpty { return nil }
            guard let k = normalize(p) else { return nil }
            keys.append(k)
        }
        return keys.isEmpty ? nil : keys
    }
}

/// A dictionary key that compares Unicode scalars exactly (no canonical
/// equivalence), unlike `String`.
struct ScalarKey: Hashable {
    let values: [UInt32]

    init(_ s: String) { values = s.unicodeScalars.map(\.value) }
    init<C: Collection>(_ s: C) where C.Element == Unicode.Scalar { values = s.map(\.value) }
}
