// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// What the reader remembers about an element when it lists it, and reads
/// again right before acting on it. A pure value, so the stale check is
/// testable without the Accessibility API.
public struct ElementSnapshot: Equatable, Sendable {
    public var role: String
    /// Title, description, placeholder and identifier: what the element is
    /// called. Its value (typed text, a label's text) is not part of it, so
    /// typing into a field does not make the field stale.
    public var name: String
    /// Frame in Quartz global points: x, y, w, h.
    public var frame: [Double]
    public var enabled: Bool
    public var pid: Int32

    public init(role: String, name: String, frame: [Double], enabled: Bool, pid: Int32) {
        self.role = role
        self.name = name
        self.frame = frame
        self.enabled = enabled
        self.pid = pid
    }

    public var center: (x: Double, y: Double)? {
        guard frame.count == 4 else { return nil }
        return (frame[0] + frame[2] / 2, frame[1] + frame[3] / 2)
    }
}

public enum ElementCheck {
    /// Frames may differ by this much (points) from rounding alone.
    public static let tolerance = 1.0

    /// nil when `now` is still the element the table listed; otherwise why
    /// not (reported as a stale target, and the round is planned again).
    /// A change of the enabled state is not staleness: it is reported on its own.
    public static func changed(_ then: ElementSnapshot, _ now: ElementSnapshot?) -> String? {
        guard let now else { return "element gone" }
        if now.pid != then.pid { return "element in another process" }
        if now.role != then.role { return "role changed" }
        if !now.name.unicodeScalars.elementsEqual(then.name.unicodeScalars) { return "label changed" }
        guard now.frame.count == 4, then.frame.count == 4 else { return "frame unknown" }
        for i in 0..<4 where abs(now.frame[i] - then.frame[i]) > tolerance { return "frame changed" }
        return nil
    }
}

/// One element as read, before and after numbering: what the table lists,
/// plus the reader's handle (`Ref`, an accessibility element in the app) and
/// the snapshot for the re-check.
public struct ElementEntry<Ref> {
    public var info: UIElementInfo
    public var actionable: Bool
    public var snapshot: ElementSnapshot
    public var ref: Ref

    public init(info: UIElementInfo, actionable: Bool, snapshot: ElementSnapshot, ref: Ref) {
        self.info = info
        self.actionable = actionable
        self.snapshot = snapshot
        self.ref = ref
    }
}

extension ElementEntry: Sendable where Ref: Sendable {}

public enum ElementOrdering {
    public static let defaultLimit = ElementTableBuilder.maxElements

    /// What sits in an open menu, popover, sheet or dialog first: it is on
    /// top, and a cap must never cut it for controls behind it. Then, within
    /// each, actionable first (enabled controls, then disabled ones, then
    /// text and images), each group in reading order; capped at `limit` and
    /// numbered from 1. Returns the entries and whether any were cut.
    public static func numbered<Ref>(_ items: [ElementEntry<Ref>], limit: Int = defaultLimit)
        -> ([ElementEntry<Ref>], Bool)
    {
        func group(_ e: ElementEntry<Ref>) -> Int {
            (e.info.layer == nil ? 3 : 0) + (e.actionable ? (e.snapshot.enabled ? 0 : 1) : 2)
        }
        let sorted = items.enumerated().sorted { a, b in
            let ka = (group(a.element), a.element.info.rect.y / 8, a.element.info.rect.x, a.offset)
            let kb = (group(b.element), b.element.info.rect.y / 8, b.element.info.rect.x, b.offset)
            return ka < kb
        }.map(\.element)
        var out = Array(sorted.prefix(max(0, limit)))
        for i in out.indices {
            out[i].info = out[i].info.numbered(i + 1, enabled: out[i].snapshot.enabled)
        }
        return (out, items.count > out.count)
    }

    /// Same elements, same names, same rectangles: the previous table still holds.
    public static func sameTable<Ref>(_ a: [ElementEntry<Ref>], _ b: [ElementEntry<Ref>]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { $0.info == $1.info }
    }
}

/// The reader's handles for the last few tables, so a command written
/// against a table shown a moment ago still finds its element (and is then
/// re-checked). Table ids are `e1`, `e2`, ... in order.
public struct ElementRefStore<Ref> {
    public var capacity: Int
    public private(set) var order: [String] = []
    private var tables: [String: [Int: ElementEntry<Ref>]] = [:]
    private var counter = 0

    public init(capacity: Int = ElementStore.defaultCapacity) { self.capacity = max(1, capacity) }

    /// Stores a numbered table; returns its id.
    public mutating func add(_ entries: [ElementEntry<Ref>]) -> String {
        counter += 1
        let id = "e\(counter)"
        var byNumber: [Int: ElementEntry<Ref>] = [:]
        for e in entries { byNumber[e.info.id] = e }
        tables[id] = byNumber
        order.append(id)
        while order.count > capacity { tables[order.removeFirst()] = nil }
        return id
    }

    public var latest: String? { order.last }

    public func lookup(table: String, n: Int) -> ElementEntry<Ref>? { tables[table]?[n] }

    public mutating func removeAll() {
        tables.removeAll()
        order.removeAll()
    }
}

extension ElementRefStore: Sendable where Ref: Sendable {}
