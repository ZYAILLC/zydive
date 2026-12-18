import Foundation

/// The History window's state and actions: search, the selected record,
/// delete one or all, "Run again" and "Save as routine". The window only
/// draws this.
@MainActor @Observable
public final class HistoryBrowser {
    public let store: HistoryStore
    public let routines: RoutineStore
    /// The search field.
    public var query = ""
    /// The record the user picked; the first one shown when nil or no
    /// longer shown.
    public private(set) var selection: HistoryRecord.ID?

    /// Starts a request as the user's own task (the island's start, with
    /// the usual safety checks). Called only when the user presses "Run again".
    @ObservationIgnored public var start: (HistoryRerun) -> Void = { _ in }
    /// A task runs now: "Run again" waits, so its words never go to the
    /// running task.
    @ObservationIgnored public var busy: () -> Bool = { false }

    public init(store: HistoryStore, routines: RoutineStore) {
        self.store = store
        self.routines = routines
    }

    /// The records that match the search, newest first.
    public var visible: [HistoryRecord] { store.search(query) }

    public func groups(now: Date, calendar: Calendar) -> [HistoryDayGroup] {
        HistoryDayGroup.group(visible, now: now, calendar: calendar)
    }

    /// The record on show in the detail pane.
    public var selected: HistoryRecord? {
        let shown = visible
        if let selection, let r = shown.first(where: { $0.id == selection }) { return r }
        return shown.first
    }

    public func select(_ id: HistoryRecord.ID) {
        selection = id
    }

    /// The window opened: records past the retention go.
    public func opened() {
        store.prune()
    }

    /// Deletes one record; the selection moves to the next one shown (or
    /// the one before when it was the last).
    public func delete(_ id: HistoryRecord.ID) {
        let shown = visible
        if let i = shown.firstIndex(where: { $0.id == id }), selected?.id == id {
            let rest = shown.filter { $0.id != id }
            selection = rest.isEmpty ? nil : rest[min(i, rest.count - 1)].id
        }
        store.delete(id)
    }

    /// Deletes every record (after the window asked the user).
    public func deleteAll() {
        store.deleteAll()
        selection = nil
        query = ""
    }

    /// Whether "Run again" can start `record` now.
    public func canRunAgain(_ record: HistoryRecord) -> Bool {
        HistoryRerun(record) != nil && !busy()
    }

    /// Why "Run again" is not offered for `record`, or nil when it is.
    public func runAgainBlocked(_ record: HistoryRecord) -> RunAgainBlock? {
        if HistoryRerun(record) == nil { return .redacted }
        if busy() { return .taskRunning }
        return nil
    }

    public enum RunAgainBlock: Hashable, Sendable {
        /// Part of the request was hidden.
        case redacted
        /// Another task runs now.
        case taskRunning
    }

    /// "Run again": the request starts again as the user's own task,
    /// planned anew from the current screen. Nothing starts while a task
    /// runs or when the request was partly hidden. True when it started.
    @discardableResult
    public func runAgain(_ id: HistoryRecord.ID) -> Bool {
        guard let record = store.record(id), let rerun = HistoryRerun(record), !busy() else { return false }
        start(rerun)
        return true
    }

    /// "Save as routine" with the name the user chose.
    @discardableResult
    public func saveRoutine(_ id: HistoryRecord.ID, name: String) throws(RoutineError) -> Routine {
        guard let record = store.record(id) else { throw .notFound }
        return try routines.save(record, name: name)
    }
}
