// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// A global keyboard shortcut: one key plus modifiers. Pure, so the rules
/// (defaults, conflicts, which key events belong to it) are tested without
/// registering anything.
public struct Shortcut: Codable, Hashable, Sendable {
    public enum Modifier: String, Codable, CaseIterable, Comparable, Sendable {
        case control, option, shift, cmd

        public var symbol: String {
            switch self {
            case .control: "⌃"
            case .option: "⌥"
            case .shift: "⇧"
            case .cmd: "⌘"
            }
        }

        /// Carbon `RegisterEventHotKey` modifier bits (controlKey, optionKey, shiftKey, cmdKey).
        public var carbon: UInt32 {
            switch self {
            case .cmd: 0x0100
            case .shift: 0x0200
            case .option: 0x0800
            case .control: 0x1000
            }
        }

        /// The device-independent `CGEventFlags` bit (same values as `NSEvent.ModifierFlags`).
        public var flag: UInt64 {
            switch self {
            case .shift: 0x0002_0000
            case .control: 0x0004_0000
            case .option: 0x0008_0000
            case .cmd: 0x0010_0000
            }
        }

        public static func < (a: Modifier, b: Modifier) -> Bool {
            let order = allCases
            return order.firstIndex(of: a)! < order.firstIndex(of: b)!
        }
    }

    public var keyCode: UInt16
    public var modifiers: Set<Modifier>

    public init(keyCode: UInt16, modifiers: Set<Modifier>) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// `"ctrl+space"` -> Shortcut; nil when a key is unknown or there is not
    /// exactly one non-modifier key.
    public init?(_ combo: String) {
        guard let keys = Keys.parseCombo(combo) else { return nil }
        var mods = Set<Modifier>()
        var key: UInt16?
        for k in keys {
            switch k {
            case "control", "rightcontrol": mods.insert(.control)
            case "option", "rightoption": mods.insert(.option)
            case "shift", "rightshift": mods.insert(.shift)
            case "cmd", "rightcmd": mods.insert(.cmd)
            default:
                guard key == nil, !Keys.isModifier(k), let c = Keys.code(k) else { return nil }
                key = c
            }
        }
        guard let key else { return nil }
        self.init(keyCode: key, modifiers: mods)
    }

    /// Push to talk: hold ⌃Space (⌃⇧Space where macOS holds ⌃Space, see `SystemShortcuts`).
    public static let defaultTalk = Shortcut(keyCode: 49, modifiers: [.control])
    /// Open the command box from any app: ⇧⌘Space. Not ⌃⇧Space (the talk
    /// fallback), not ⌃⌥ (the VoiceOver keys), and none of macOS's own Space shortcuts.
    public static let defaultOpenBox = Shortcut(keyCode: 49, modifiers: [.shift, .cmd])

    public var carbonModifiers: UInt32 { modifiers.reduce(0) { $0 | $1.carbon } }

    /// The device-independent modifier bits of this shortcut.
    public var flags: UInt64 { modifiers.reduce(0) { $0 | $1.flag } }

    /// The modifiers set in `raw` (`CGEventFlags` / `NSEvent.ModifierFlags`
    /// bits); caps lock, fn and the side bits are left out.
    public static func modifiers(fromFlags raw: UInt64) -> Set<Modifier> {
        Set(Modifier.allCases.filter { raw & $0.flag != 0 })
    }

    /// Modifier symbols in the order macOS menus use: "⌃⇧".
    public var modifierSymbols: String { modifiers.sorted().map(\.symbol).joined() }

    /// The key without modifiers: a `ShortcutKeyName` for keys that have a
    /// name to translate, otherwise the character on a US keyboard.
    public var key: ShortcutKeyName { ShortcutKeyName(keyCode: keyCode) }

    /// Shown with the key name translated by the caller: "⌃⇧" + "Space".
    public func display(keyName: (ShortcutKeyName) -> String) -> String {
        modifierSymbols + keyName(key)
    }

    public static let escapeKeyCode: UInt16 = Keys.escapeKeyCode

    static let functionKeys: Set<UInt16> = [
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90,
    ]
    public var isFunctionKey: Bool { Self.functionKeys.contains(keyCode) }
}

/// The key part of a shortcut as the interface shows it. Named keys
/// (Space, Return, arrows, F-keys) have a string-table key, because their
/// names differ by language ("Space" / "空格"); character keys are shown as
/// the character.
public enum ShortcutKeyName: Hashable, Sendable {
    /// A named key; `l10nKey` holds its interface string key.
    case named(String)
    /// A character key, shown as is ("K", "/").
    case character(String)
    /// A key code with no known name.
    case code(UInt16)

    static let names: [UInt16: String] = [
        49: "space", 36: "return", 48: "tab", 51: "delete", 53: "escape", 117: "forwardDelete",
        115: "home", 119: "end", 116: "pageUp", 121: "pageDown",
        123: "left", 124: "right", 125: "down", 126: "up",
    ]

    static let functionKeyNumbers: [UInt16: Int] = [
        122: 1, 120: 2, 99: 3, 118: 4, 96: 5, 97: 6, 98: 7, 100: 8, 101: 9, 109: 10, 103: 11, 111: 12,
        105: 13, 107: 14, 113: 15, 106: 16, 64: 17, 79: 18, 80: 19, 90: 20,
    ]

    public init(keyCode: UInt16) {
        if let n = Self.names[keyCode] {
            self = .named(n)
        } else if let f = Self.functionKeyNumbers[keyCode] {
            self = .character("F\(f)")
        } else if let c = Keys.table.first(where: { $0.code == keyCode && $0.name.count == 1 && $0.name != "+" }) {
            self = .character(c.name.uppercased())
        } else {
            self = .code(keyCode)
        }
    }

    /// The string-table key of a named key, e.g. `settings.shortcuts.key.space`.
    public var l10nKey: String? {
        if case .named(let n) = self { return "settings.shortcuts.key." + n }
        return nil
    }
}

/// What a shortcut of this app does.
public enum ShortcutAction: String, Hashable, Sendable, Codable, CaseIterable {
    /// Hold to talk; a tap starts talking and the next tap ends it.
    case talk
    /// Open the command box.
    case openBox
    /// Stop everything (in addition to Esc twice).
    case stop
    /// Start or end a realtime conversation.
    case live
}

/// The user's shortcuts. `talk` nil means "never chosen": the default for
/// this Mac applies (see `TalkShortcutChoice`).
public struct ShortcutSettings: Codable, Hashable, Sendable {
    public var talk: Shortcut?
    public var openBox: Shortcut?
    public var stop: Shortcut?
    public var live: Shortcut?

    public init(talk: Shortcut? = nil, openBox: Shortcut? = .defaultOpenBox, stop: Shortcut? = nil, live: Shortcut? = nil) {
        self.talk = talk
        self.openBox = openBox
        self.stop = stop
        self.live = live
    }

    public subscript(action: ShortcutAction) -> Shortcut? {
        get {
            switch action {
            case .talk: talk
            case .openBox: openBox
            case .stop: stop
            case .live: live
            }
        }
        set {
            switch action {
            case .talk: talk = newValue
            case .openBox: openBox = newValue
            case .stop: stop = newValue
            case .live: live = newValue
            }
        }
    }
}
