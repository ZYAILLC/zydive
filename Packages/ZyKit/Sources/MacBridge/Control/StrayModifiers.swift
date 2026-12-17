import AppCore
import CoreGraphics
import Foundation

/// Modifier keys left down by a run that crashed or was killed while it
/// held them: macOS still thinks ⌘ or ⇧ is pressed, and every key the user
/// types becomes a shortcut. The app calls `release` at launch.
///
/// A modifier is stray when the session's combined state has it but the
/// hardware keyboard does not (nobody is physically holding it). Each one
/// gets a tagged key-up to the whole system. Keys the held-keys record says
/// were down are let go too, so a held letter or Return does not linger.
public enum StrayModifiers {
    /// Modifier names in `Keys` and their device-independent flag bits.
    static let modifiers: [(name: String, flag: UInt64)] = [
        ("shift", 0x0002_0000), ("control", 0x0004_0000), ("option", 0x0008_0000), ("cmd", 0x0010_0000),
        ("fn", 0x0080_0000),
    ]

    /// The modifier names set in `combined` but not in `hardware`.
    public static func stray(combined: UInt64, hardware: UInt64) -> [String] {
        modifiers.filter { combined & $0.flag != 0 && hardware & $0.flag == 0 }.map(\.name)
    }

    /// The key-ups that let go of `recorded` non-modifier keys, then of the
    /// `stray` modifiers, each modifier's key-up carrying the modifiers still
    /// down after it. A recorded modifier is let go only when it is stray:
    /// the user may really be holding it now.
    public static func releaseEvents(stray: [String], recorded: [String]) -> [OSEvent] {
        var others: [String] = []
        for k in recorded where !Keys.isModifier(k) && Keys.code(k) != nil && !others.contains(k) { others.append(k) }
        var down = Keys.flags(for: stray)
        var out = others.map { OSEvent(.keyUp, key: $0, flags: down) }
        for m in stray.reversed() {
            down &= ~Keys.flags(for: [m])
            out.append(OSEvent(.keyUp, key: m, flags: down))
        }
        return out
    }

    /// Reads the flag states, lets go of whatever is stray, clears the
    /// record. Returns the keys let go.
    @discardableResult
    public static func release(
        flags: () -> (combined: UInt64, hardware: UInt64) = StrayModifiers.currentFlags, record: HeldKeysRecord?,
        poster: any EventPosting
    ) -> [String] {
        let f = flags()
        let recorded = record?.read() ?? []
        let events = releaseEvents(stray: stray(combined: f.combined, hardware: f.hardware), recorded: recorded)
        for e in events { try? poster.post(e, to: .system) }
        record?.clear()
        return events.compactMap(\.key)
    }

    /// The session's combined modifier state and the hardware keyboard's.
    public static func currentFlags() -> (combined: UInt64, hardware: UInt64) {
        (
            CGEventSource.flagsState(.combinedSessionState).rawValue,
            CGEventSource.flagsState(.hidSystemState).rawValue
        )
    }
}

/// A small file naming the keys this app holds down right now, so the next
/// launch can let go of them after a crash. The input backend writes it
/// whenever its held keys change (`InputEnvironment.heldRecord`) and
/// removes it when everything is let go. Key names only, nothing typed.
public struct HeldKeysRecord: Sendable {
    public let url: URL

    public init(url: URL) { self.url = url }

    /// `held-keys.json` in the app's data folder.
    public static func standard() -> HeldKeysRecord {
        HeldKeysRecord(url: Brand.dataDirectory().appending(path: "held-keys.json"))
    }

    public func write(_ keys: [String]) {
        if keys.isEmpty {
            clear()
            return
        }
        let names = keys.filter { Keys.code($0) != nil }
        guard let data = try? JSONEncoder().encode(names) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    public func read() -> [String] {
        guard let data = try? Data(contentsOf: url), let keys = try? JSONDecoder().decode([String].self, from: data)
        else { return [] }
        return keys.filter { Keys.code($0) != nil }
    }

    public func clear() { try? FileManager.default.removeItem(at: url) }
}
