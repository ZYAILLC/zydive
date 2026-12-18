import Foundation

/// The finished tasks in History, newest first, kept in `history.json` in
/// the app's data folder (0600, replaced atomically, `DataDirectory`).
///
/// Follows the retention setting: records older than it are dropped when
/// History loads, when a task is added, when the window opens and when the
/// setting changes; "Don't keep" (`.off`) records nothing and drops what
/// was kept. At most `maxRecords` are kept.
@MainActor @Observable
public final class HistoryStore {
    public static let fileName = "history.json"
    public static let maxRecords = 500
    /// Format of `history.json`.
    public static let formatVersion = 1

    /// Newest first.
    public private(set) var records: [HistoryRecord] = []
    public private(set) var retention: HistoryRetention
    /// The last save or delete did not reach the disk.
    public private(set) var saveFailed = false
    /// `history.json` was there but could not be read; it is replaced at
    /// the next save.
    public private(set) var loadFailed = false

    /// nil: in memory only (previews and pictures).
    @ObservationIgnored private let directory: DataDirectory?
    @ObservationIgnored private let now: () -> Date

    public init(directory: DataDirectory?, retention: HistoryRetention, now: @escaping () -> Date = Date.init) {
        self.directory = directory
        self.retention = retention
        self.now = now
    }

    /// Whether tasks are recorded now.
    public var isRecording: Bool { retention != .off }

    struct File: Codable {
        var version: Int
        var records: [HistoryRecord]
    }

    /// Reads `history.json` and drops what the retention no longer keeps.
    /// A store without a folder keeps what it holds.
    public func load() {
        guard let directory else { return }
        loadFailed = false
        records = []
        do {
            if let file = try directory.readJSON(File.self, from: Self.fileName) {
                records = file.records.sorted { $0.startedAt > $1.startedAt }
            }
        } catch {
            loadFailed = true
        }
        prune()
    }

    /// Adds a finished task (nothing while History is off).
    public func add(_ record: HistoryRecord) {
        guard isRecording else { return }
        records.removeAll { $0.id == record.id }
        let i = records.firstIndex { $0.startedAt <= record.startedAt } ?? records.count
        records.insert(record, at: i)
        if !dropExpired() { save() }
    }

    /// Applies a new retention setting at once.
    public func setRetention(_ retention: HistoryRetention) {
        guard retention != self.retention else { return }
        self.retention = retention
        prune()
    }

    /// Drops the records older than the retention (all when off) and the
    /// oldest beyond `maxRecords`, and saves when anything went.
    public func prune() {
        _ = dropExpired()
    }

    /// True when something was dropped (and the change saved).
    private func dropExpired() -> Bool {
        let before = records.count
        if retention == .off {
            records.removeAll()
        } else if let keep = retention.seconds {
            let cutoff = now().addingTimeInterval(-keep)
            records.removeAll { $0.startedAt < cutoff }
        }
        if records.count > Self.maxRecords { records.removeLast(records.count - Self.maxRecords) }
        guard records.count != before else { return false }
        if records.isEmpty { removeFile() } else { save() }
        return true
    }

    public func record(_ id: HistoryRecord.ID) -> HistoryRecord? {
        records.first { $0.id == id }
    }

    /// Deletes one record.
    public func delete(_ id: HistoryRecord.ID) {
        let before = records.count
        records.removeAll { $0.id == id }
        guard records.count != before else { return }
        if records.isEmpty { removeFile() } else { save() }
    }

    /// Deletes every record, and the file with them.
    public func deleteAll() {
        records.removeAll()
        removeFile()
    }

    /// The records whose request or app names contain every word of
    /// `query` (ignoring case, accents and width), newest first.
    public func search(_ query: String) -> [HistoryRecord] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return records }
        return records.filter { HistorySearch.matches($0, terms: terms) }
    }

    private func save() {
        guard let directory else { return }
        do {
            try directory.writeJSON(File(version: Self.formatVersion, records: records), to: Self.fileName)
            saveFailed = false
            loadFailed = false
        } catch {
            saveFailed = true
        }
    }

    private func removeFile() {
        guard let directory else { return }
        do {
            try directory.remove(Self.fileName)
            saveFailed = false
            loadFailed = false
        } catch {
            saveFailed = true
        }
    }
}

/// Search in History: the request and the app names.
public enum HistorySearch {
    static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]

    public static func matches(_ record: HistoryRecord, query: String) -> Bool {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        return terms.isEmpty || matches(record, terms: terms)
    }

    static func matches(_ record: HistoryRecord, terms: [String]) -> Bool {
        let fields = [record.request] + record.apps
        return terms.allSatisfy { term in fields.contains { $0.range(of: term, options: options) != nil } }
    }
}

/// History's list, grouped by day: today, yesterday, then each earlier day.
public struct HistoryDayGroup: Hashable, Sendable, Identifiable {
    public enum Day: Hashable, Sendable {
        case today, yesterday
        /// The start of an earlier day.
        case earlier(Date)
    }

    public let day: Day
    public let records: [HistoryRecord]
    public var id: Day { day }

    /// `records` (newest first) grouped by the day they started in
    /// `calendar`, relative to `now`.
    public static func group(_ records: [HistoryRecord], now: Date, calendar: Calendar) -> [HistoryDayGroup] {
        let today = calendar.startOfDay(for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        var groups: [HistoryDayGroup] = []
        for record in records {
            let start = calendar.startOfDay(for: record.startedAt)
            let day: Day = start >= today ? .today : start == yesterday ? .yesterday : .earlier(start)
            if let last = groups.last, last.day == day {
                groups[groups.count - 1] = HistoryDayGroup(day: day, records: last.records + [record])
            } else {
                groups.append(HistoryDayGroup(day: day, records: [record]))
            }
        }
        return groups
    }
}
