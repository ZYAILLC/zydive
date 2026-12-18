import Foundation

/// The settings pages' model for memory, app notes and common words. Every
/// change is saved at once; a change that was refused leaves its reason in
/// `problem` for the page to show, and changes nothing.
@MainActor @Observable
public final class PersonalDataModel {
    public private(set) var memory: MemoryContents
    public private(set) var notes: AppNotesBook
    public private(set) var words: [String]
    /// Why the last change was refused, and on which list.
    public private(set) var problem: Problem?
    /// The app whose notes are on show.
    public var selectedApp: String?

    public struct Problem: Hashable, Sendable {
        public enum Area: Hashable, Sendable {
            case memory, appNotes, commonWords
        }

        public let area: Area
        public let error: PersonalDataError
    }

    @ObservationIgnored public let data: PersonalData

    public init(data: PersonalData) {
        self.data = data
        memory = data.memory.current
        notes = data.appNotes.current
        words = data.commonWords.words
        selectedApp = notes.apps.first?.id
        problem = Self.unreadable(data)
    }

    /// Reads the files again.
    public func refresh() {
        data.reload()
        read()
        problem = Self.unreadable(data)
    }

    // MARK: memory

    public func forget(_ id: UUID) { run(.memory) { () throws(PersonalDataError) in try data.memory.remove(id) } }

    public func clearMemory() { run(.memory) { () throws(PersonalDataError) in try data.memory.clear() } }

    /// Memory entries as the page lists them: preferences first, newest first.
    public var memoryEntries: [MemoryEntry] { memory.preferences + memory.requests }

    // MARK: app notes

    public var selectedNotes: AppNoteSet? { selectedApp.flatMap { notes[$0] } }

    /// Adds an app (or selects it when it is there already).
    public func addApp(bundleID: String?, name: String) {
        var id: String?
        run(.appNotes) { () throws(PersonalDataError) in id = try data.appNotes.addApp(bundleID: bundleID, name: name) }
        if let id { selectedApp = id }
    }

    public func removeApp(_ id: String) {
        run(.appNotes) { () throws(PersonalDataError) in try data.appNotes.removeApp(id) }
    }

    /// Adds a note to the selected app. Returns whether it was added (the
    /// field is then emptied).
    @discardableResult
    public func addNote(_ text: String) -> Bool {
        guard let id = selectedApp else { return false }
        return run(.appNotes) { () throws(PersonalDataError) in try data.appNotes.addNote(text, to: id) }
    }

    public func removeNote(at index: Int) {
        guard let id = selectedApp else { return }
        run(.appNotes) { () throws(PersonalDataError) in try data.appNotes.removeNote(at: index, from: id) }
    }

    // MARK: common words

    /// Adds the words in `text` (comma separated). Returns whether any was added.
    @discardableResult
    public func addWords(_ text: String) -> Bool {
        run(.commonWords) { () throws(PersonalDataError) in _ = try data.commonWords.add(text) }
    }

    public func removeWord(_ word: String) {
        run(.commonWords) { () throws(PersonalDataError) in try data.commonWords.remove(word) }
    }

    /// The problem shown under `area`, if the last refused change was there.
    public func problem(in area: Problem.Area) -> PersonalDataError? {
        problem?.area == area ? problem?.error : nil
    }

    // MARK: inside

    @discardableResult
    private func run(_ area: Problem.Area, _ change: () throws(PersonalDataError) -> Void) -> Bool {
        defer { read() }
        do {
            try change()
            problem = Self.unreadable(data)
            return true
        } catch {
            problem = Problem(area: area, error: error)
            return false
        }
    }

    private func read() {
        memory = data.memory.current
        notes = data.appNotes.current
        words = data.commonWords.words
        if let id = selectedApp, notes[id] == nil { selectedApp = notes.apps.first?.id }
        if selectedApp == nil { selectedApp = notes.apps.first?.id }
    }

    private static func unreadable(_ data: PersonalData) -> Problem? {
        if data.memory.isUnreadable { return Problem(area: .memory, error: .unreadable) }
        if data.appNotes.isUnreadable { return Problem(area: .appNotes, error: .unreadable) }
        if data.commonWords.isUnreadable { return Problem(area: .commonWords, error: .unreadable) }
        return nil
    }
}
