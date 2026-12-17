// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// What macOS itself holds on this Mac. With more than one keyboard input
/// source, macOS switches the source on ⌃Space (and ⌃⌥Space), which is also
/// the default talk shortcut: holding it then changes the keyboard layout
/// instead of talking. Almost every Mac set up for Chinese has two sources
/// (ABC and Pinyin). Pure: the caller reads the two preference values.
public enum SystemShortcuts {
    /// The talk shortcut on a Mac where macOS holds ⌃Space: hold ⌃⇧Space.
    public static let fallbackTalk = Shortcut(keyCode: 49, modifiers: [.control, .shift])

    /// The enabled input-source shortcuts, from `AppleSymbolicHotKeys` in
    /// `com.apple.symbolichotkeys` (60 = previous source, 61 = next source).
    /// A Mac that never changed them has no entry: the macOS defaults apply.
    public static func inputSourceShortcuts(symbolicHotKeys: [String: Any]?) -> [Shortcut] {
        let defaults: [(id: String, shortcut: Shortcut)] = [
            ("60", Shortcut(keyCode: 49, modifiers: [.control])),
            ("61", Shortcut(keyCode: 49, modifiers: [.control, .option])),
        ]
        var out: [Shortcut] = []
        for d in defaults {
            guard let entry = symbolicHotKeys?[d.id] as? [String: Any] else {
                out.append(d.shortcut)
                continue
            }
            guard (entry["enabled"] as? NSNumber)?.boolValue ?? false else { continue }
            let parameters = ((entry["value"] as? [String: Any])?["parameters"] as? [NSNumber]) ?? []
            guard parameters.count >= 3, let key = UInt16(exactly: parameters[1].intValue) else {
                out.append(d.shortcut)
                continue
            }
            out.append(Shortcut(keyCode: key, modifiers: Shortcut.modifiers(fromFlags: parameters[2].uint64Value)))
        }
        return out
    }

    /// How many keyboard input sources the user can switch between, from
    /// `AppleEnabledInputSources` (`com.apple.HIToolbox`). Keyboard layouts
    /// and input modes count (Pinyin's modes are what the menu offers); an
    /// input method counts only when none of its modes is listed; the emoji
    /// palette and other non-keyboard methods never count.
    public static func keyboardSources(_ enabled: [[String: Any]]?) -> Int {
        let list = enabled ?? []
        let withModes = Set(
            list.filter { ($0["InputSourceKind"] as? String) == "Input Mode" }.compactMap { $0["Bundle ID"] as? String })
        return list.filter { entry in
            switch entry["InputSourceKind"] as? String {
            case "Keyboard Layout", "Input Mode":
                return true
            case "Keyboard Input Method":
                guard let id = entry["Bundle ID"] as? String else { return true }
                return !withModes.contains(id)
            case "Non Keyboard Input Method":
                return false
            default:
                return entry["InputSourceKind"] != nil
            }
        }.count
    }

    /// True when macOS acts on `s` itself: it switches the input source.
    public static func holds(_ s: Shortcut, symbolicHotKeys: [String: Any]?, keyboardSources: Int) -> Bool {
        keyboardSources > 1 && inputSourceShortcuts(symbolicHotKeys: symbolicHotKeys).contains(s)
    }
}

/// The two macOS preference values the shortcut choice depends on.
public struct SystemShortcutState: @unchecked Sendable {
    // @unchecked: plist values (NSNumber, NSDictionary, NSArray, NSString) are immutable here.
    public var symbolicHotKeys: [String: Any]?
    public var keyboardSources: Int

    public init(symbolicHotKeys: [String: Any]?, keyboardSources: Int) {
        self.symbolicHotKeys = symbolicHotKeys
        self.keyboardSources = keyboardSources
    }

    public init(symbolicHotKeys: [String: Any]?, enabledInputSources: [[String: Any]]?) {
        self.init(symbolicHotKeys: symbolicHotKeys, keyboardSources: SystemShortcuts.keyboardSources(enabledInputSources))
    }

    public func holds(_ s: Shortcut) -> Bool {
        SystemShortcuts.holds(s, symbolicHotKeys: symbolicHotKeys, keyboardSources: keyboardSources)
    }
}

/// Picks the talk shortcut at launch and says when it moved.
///
/// - Never chosen: ⌃Space, or ⌃⇧Space where macOS holds ⌃Space; the first
///   time that happens the user is told once.
/// - A saved ⌃Space that macOS now holds moves to ⌃⇧Space once, is saved,
///   and the user is told. Choosing ⌃Space again afterwards is kept (it is
///   the user's decision; Settings shows the conflict as a warning).
/// - Any other saved shortcut is left alone.
public enum TalkShortcutChoice {
    public struct Result: Equatable, Sendable {
        /// The shortcut to register.
        public var talk: Shortcut
        /// The value to save; nil when nothing changes in the settings.
        public var save: Shortcut?
        /// Tell the user the shortcut moved (from ⌃Space to `talk`).
        public var notice: ShortcutNotice?
        /// Remember that the move was announced (never announce it twice).
        public var markMoved: Bool
    }

    /// - Parameters:
    ///   - saved: the user's saved talk shortcut, nil when never chosen.
    ///   - movedBefore: the move was already made and announced on an earlier launch.
    public static func resolve(saved: Shortcut?, movedBefore: Bool, system: SystemShortcutState) -> Result {
        let held = system.holds(Shortcut.defaultTalk)
        let fallback = SystemShortcuts.fallbackTalk
        guard let saved else {
            guard held else { return Result(talk: Shortcut.defaultTalk, save: nil, notice: nil, markMoved: false) }
            return Result(
                talk: fallback, save: nil, notice: movedBefore ? nil : .talkMoved(from: .defaultTalk, to: fallback),
                markMoved: !movedBefore)
        }
        if saved == Shortcut.defaultTalk, held, !movedBefore {
            return Result(talk: fallback, save: fallback, notice: .talkMoved(from: saved, to: fallback), markMoved: true)
        }
        return Result(talk: saved, save: nil, notice: nil, markMoved: false)
    }
}

/// Something the interface tells the user about shortcuts. Texts live in
/// the string tables under `l10nKey`; `arguments` fill its placeholders.
public enum ShortcutNotice: Hashable, Sendable {
    /// macOS uses `from` to switch the input source, so talk is now `to`.
    case talkMoved(from: Shortcut, to: Shortcut)
    /// Another app already registered `shortcut`; `action` has no shortcut until it is changed.
    case taken(ShortcutAction, Shortcut)
    /// Registering `shortcut` failed for another reason.
    case failed(ShortcutAction, Shortcut)

    public var l10nKey: String {
        switch self {
        case .talkMoved: "settings.shortcuts.notice.talkMoved"
        case .taken(let a, _): "settings.shortcuts.notice.taken." + a.rawValue
        case .failed(let a, _): "settings.shortcuts.notice.failed." + a.rawValue
        }
    }

    /// The shortcuts the text names, in placeholder order.
    public var shortcuts: [Shortcut] {
        switch self {
        case .talkMoved(let from, let to): [from, to]
        case .taken(_, let s), .failed(_, let s): [s]
        }
    }
}
