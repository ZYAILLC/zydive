// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import Foundation

/// The reader's handle on one listed element: the live node, plus where it
/// sits (web page, toolbar) for the safety rules.
public struct ElementRef<Node> {
    public var node: Node
    public var traits: ElementTraits

    public init(node: Node, traits: ElementTraits) {
        self.node = node
        self.traits = traits
    }
}

extension ElementRef: Sendable where Node: Sendable {}

/// Turns one walk into a numbered element table, as Freefall's
/// `ElementReader.table` and `publishTable` do:
///
/// - Open menus, popovers, sheets and dialogs first, then actionable
///   elements, each group in reading order; at most 150, numbered from 1.
/// - Every element passes the table rules (`ElementTableBuilder`): text is
///   cleaned, and elements whose centre is off the frame are dropped.
/// - Every frame is read again. A table that lists exactly what the previous
///   one listed (same app, same frame size) keeps its id and only moves on to
///   the new frame; its handles are replaced by the ones just read, so a
///   view the app rebuilt with the same content is still acted on. Any change
///   gets the next id (`e1`, `e2`, ...; ids only go up). The handles of the
///   last 8 tables are kept.
public struct ElementTableMaker<Node> {
    public let capacity: Int
    /// Oldest first.
    private var tables: [(id: String, entries: [Int: ElementEntry<ElementRef<Node>>])] = []
    private var counter = 0
    private var last: Last?

    struct Last {
        var id: String
        var pid: pid_t
        var width: Int
        var height: Int
        var items: [UIElementInfo]
        var truncated: Bool
    }

    public init(capacity: Int = ElementStore.defaultCapacity) {
        self.capacity = max(1, capacity)
    }

    /// Ids of the tables whose handles are kept, oldest first.
    public var tableIDs: [String] { tables.map(\.id) }

    /// The table for frame `frameSeq`. `cut`: the walk stopped before the
    /// end of the tree. `unchanged`: the previous table still holds.
    public mutating func make(
        _ found: [WalkedElement<Node>], cut: Bool, frameSeq: UInt32, mapping: Mapping, pid: pid_t,
        limit: Int = ElementTableBuilder.maxElements
    ) throws(ElementTableError) -> (table: ElementTable, unchanged: Bool) {
        let entries = found.map { w in
            ElementEntry(
                info: w.info, actionable: ElementWalk.actionable.contains(w.info.role), snapshot: w.snapshot,
                ref: ElementRef(node: w.node, traits: w.traits))
        }
        let (numbered, orderingCut) = ElementOrdering.numbered(entries, limit: limit)
        let draft = try ElementTableBuilder.build(
            id: "draft", frameSeq: frameSeq, width: mapping.shotW, height: mapping.shotH,
            elements: numbered.map(\.info), truncated: cut || orderingCut)
        let listed = draft.ordered
        // Only what the table lists can be acted on, with the text the table shows.
        var kept: [Int: ElementEntry<ElementRef<Node>>] = [:]
        for e in numbered {
            guard let info = draft.items[e.info.id] else { continue }
            var e = e
            e.info = info
            kept[info.id] = e
        }
        if let last, last.pid == pid, last.width == draft.width, last.height == draft.height,
            last.truncated == draft.truncated, last.items == listed,
            let index = tables.lastIndex(where: { $0.id == last.id })
        {
            tables[index].entries = kept
            return (table(draft, id: last.id), true)
        }
        counter += 1
        let id = "e\(counter)"
        tables.append((id, kept))
        if tables.count > capacity { tables.removeFirst(tables.count - capacity) }
        last = Last(id: id, pid: pid, width: draft.width, height: draft.height, items: listed, truncated: draft.truncated)
        return (table(draft, id: id), false)
    }

    private func table(_ draft: ElementTable, id: String) -> ElementTable {
        ElementTable(
            id: id, frameSeq: draft.frameSeq, items: draft.items, truncated: draft.truncated, width: draft.width,
            height: draft.height, order: draft.order)
    }

    /// The element listed as `#n` in table `table`, while that table is one of the last 8.
    public func entry(table: String, n: Int) -> ElementEntry<ElementRef<Node>>? {
        tables.last { $0.id == table }?.entries[n]
    }

    /// The next table gets a new id even if it lists the same elements
    /// (the app could not be read in between).
    public mutating func forgetLast() { last = nil }

    /// Forget every table (the task ended). Ids keep increasing.
    public mutating func reset() {
        tables.removeAll()
        last = nil
    }
}

extension ElementTableMaker: Sendable where Node: Sendable {}
