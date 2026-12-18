import Foundation

/// A task saved from History to run again by name ("Save as routine").
///
/// Keeps the request and the titles of the steps that worked, as hints;
/// never coordinates, typed text or screenshots. Running one plans the task
/// anew, and its sends and deletes ask like any other task's.
public struct Routine: Hashable, Sendable, Codable, Identifiable {
    public let id: UUID
    /// The name it is started by; the user may change it.
    public var name: String
    public let request: String
    public let mode: RunMode
    /// Titles of the steps that finished, in order (`StepPhrase` keys).
    public let hints: [HistoryText]
    /// The History record it was saved from.
    public let record: UUID
    public let savedAt: Date

    public init(
        id: UUID = UUID(), name: String, request: String, mode: RunMode, hints: [HistoryText], record: UUID,
        savedAt: Date
    ) {
        self.id = id
        self.name = name
        self.request = request
        self.mode = mode
        self.hints = hints
        self.record = record
        self.savedAt = savedAt
    }

    /// Longest name, in characters.
    public static let nameLimit = 60

    /// The name as it is kept: one line, at most `nameLimit` characters;
    /// nil when nothing is left.
    public static func cleanName(_ raw: String) -> String? {
        let name = HistoryRedaction.clean(raw, limit: nameLimit)
        return name.isEmpty ? nil : name
    }

    /// A name to start from: the request's first `nameLimit` characters.
    public static func suggestedName(for record: HistoryRecord) -> String {
        HistoryRedaction.clean(record.request, limit: nameLimit)
    }
}

/// Why a routine could not be saved or renamed.
public enum RoutineError: Error, Hashable, Sendable {
    /// The name is empty.
    case emptyName
    /// Another routine has this name.
    case duplicateName
    /// Part of the request was hidden (a password or key); it cannot be saved.
    case redacted
    case notFound
    /// The file could not be written.
    case saveFailed
    /// Another AI tool wrote the request: a routine runs as the user's own
    /// words, so it is not made from one.
    case fromOtherTool
}

/// The saved routines, in `routines.json` in the app's data folder (0600,
/// replaced atomically).
@MainActor @Observable
public final class RoutineStore {
    public static let fileName = "routines.json"
    public static let formatVersion = 1
    public static let maxRoutines = 200

    public private(set) var routines: [Routine] = []
    public private(set) var loadFailed = false

    @ObservationIgnored private let directory: DataDirectory?
    @ObservationIgnored private let now: () -> Date

    public init(directory: DataDirectory?, now: @escaping () -> Date = Date.init) {
        self.directory = directory
        self.now = now
    }

    struct File: Codable {
        var version: Int
        var routines: [Routine]
    }

    /// Reads `routines.json`. A store without a folder keeps what it holds.
    public func load() {
        guard let directory else { return }
        loadFailed = false
        routines = []
        do {
            routines = try directory.readJSON(File.self, from: Self.fileName)?.routines ?? []
        } catch {
            loadFailed = true
        }
    }

    /// The routine saved from `record`, if any.
    public func routine(from record: HistoryRecord.ID) -> Routine? {
        routines.first { $0.record == record }
    }

    /// Saves `record` as a routine called `name`. Saving the same record
    /// again renames the routine it already has.
    @discardableResult
    public func save(_ record: HistoryRecord, name raw: String) throws(RoutineError) -> Routine {
        guard let rerun = HistoryRerun(record) else { throw .redacted }
        guard !record.origin.isExternal else { throw .fromOtherTool }
        guard let name = Routine.cleanName(raw) else { throw .emptyName }
        if let existing = routine(from: record.id) {
            return try rename(existing.id, to: name)
        }
        guard !taken(name, except: nil) else { throw .duplicateName }
        let hints = record.steps.filter { $0.status == .done }.map(\.title)
        let routine = Routine(
            name: name, request: rerun.text, mode: rerun.mode, hints: hints, record: record.id, savedAt: now())
        var next = routines + [routine]
        if next.count > Self.maxRoutines { next.removeFirst(next.count - Self.maxRoutines) }
        try commit(next)
        return routine
    }

    @discardableResult
    public func rename(_ id: Routine.ID, to raw: String) throws(RoutineError) -> Routine {
        guard let i = routines.firstIndex(where: { $0.id == id }) else { throw .notFound }
        guard let name = Routine.cleanName(raw) else { throw .emptyName }
        guard !taken(name, except: id) else { throw .duplicateName }
        var next = routines
        next[i].name = name
        try commit(next)
        return next[i]
    }

    public func remove(_ id: Routine.ID) throws(RoutineError) {
        try commit(routines.filter { $0.id != id })
    }

    /// The routine a request starts by name: the name alone, or after
    /// "run" / "运行" / "执行", ignoring case, spaces and a final full stop.
    /// Nil for anything else, so a request that only mentions a routine's
    /// name is planned as it was said.
    public func match(_ request: String) -> Routine? {
        let said = Self.spokenName(request)
        guard !said.isEmpty else { return nil }
        return routines.first { $0.name.compare(said, options: HistorySearch.options) == .orderedSame }
    }

    static let starters = ["run ", "运行", "执行"]
    static let endings: Set<Character> = [".", "!", "?", "。", "！", "？"]

    static func spokenName(_ request: String) -> String {
        var t = request.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = t.last, endings.contains(last) { t.removeLast() }
        for s in starters where t.lowercased().hasPrefix(s) {
            t = String(t.dropFirst(s.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        return t
    }

    private func taken(_ name: String, except id: Routine.ID?) -> Bool {
        routines.contains { $0.id != id && $0.name.compare(name, options: HistorySearch.options) == .orderedSame }
    }

    private func commit(_ next: [Routine]) throws(RoutineError) {
        if let directory {
            do {
                if next.isEmpty {
                    try directory.remove(Self.fileName)
                } else {
                    try directory.writeJSON(File(version: Self.formatVersion, routines: next), to: Self.fileName)
                }
            } catch {
                throw .saveFailed
            }
        }
        routines = next
        loadFailed = false
    }
}
