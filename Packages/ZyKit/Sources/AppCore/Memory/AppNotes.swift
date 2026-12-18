// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// The user's notes for one app ("In Mail, sign with 'Best, Sam'").
public struct AppNoteSet: Codable, Hashable, Sendable, Identifiable {
    /// The app's bundle id, when it was picked from the apps on this Mac.
    public var bundleID: String?
    /// The app's name as macOS shows it.
    public var name: String
    public var notes: [String]

    public init(bundleID: String?, name: String, notes: [String] = []) {
        self.bundleID = bundleID
        self.name = name
        self.notes = notes
    }

    public var id: String {
        bundleID.map { "bundle:" + $0.lowercased() } ?? "name:" + AppNotesBook.nameKey(name)
    }

    /// Whether these notes are for `app`. Bundle ids decide when both are
    /// known, so a different app that takes the same name never gets the
    /// notes; otherwise names compare without case, spaces or a trailing
    /// ".app" ("Mail" and "mail.app", never "Mailspring").
    public func matches(_ app: AppRef) -> Bool {
        if let mine = bundleID, let theirs = app.bundleID {
            return mine.caseInsensitiveCompare(theirs) == .orderedSame
        }
        let key = AppNotesBook.nameKey(name)
        return !key.isEmpty && key == AppNotesBook.nameKey(app.name)
    }
}

/// Every app's notes: at most 10 apps, 5 notes each, 200 characters a note.
///
/// Notes reach the model only while their app is in front (decided anew
/// every turn from that turn's screen), and only as preferences: they never
/// change a safety rule. The safety gate, confirmations and modes do not
/// read them at all.
public struct AppNotesBook: Codable, Hashable, Sendable {
    public static let maxApps = 10
    public static let maxNotes = 5
    public static let maxNoteChars = 200
    public static let maxNameChars = 256

    public var version = 1
    public var apps: [AppNoteSet]

    public init(apps: [AppNoteSet] = []) {
        self.apps = apps
    }

    public static let empty = AppNotesBook()

    public var isEmpty: Bool { apps.allSatisfy(\.notes.isEmpty) }

    /// The notes for the app in front, or nil when it has none (or nothing
    /// is in front).
    public func notes(forFront app: AppRef?) -> FrontAppNotes? {
        guard let app, let set = apps.first(where: { $0.matches(app) }), !set.notes.isEmpty else { return nil }
        return FrontAppNotes(app: app.name, notes: set.notes)
    }

    public subscript(id: String) -> AppNoteSet? { apps.first { $0.id == id } }

    /// How app names compare: case, spaces and a trailing ".app" do not matter.
    static func nameKey(_ name: String) -> String {
        var key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if key.hasSuffix(".app") { key.removeLast(4) }
        return key.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    enum CodingKeys: String, CodingKey {
        case version, apps
    }

    /// The file can be edited by hand: only what the caps allow is kept, and
    /// a version this build does not know does not read.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        guard version == 1 else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: c, debugDescription: "unknown version")
        }
        let raw = try c.decode([AppNoteSet].self, forKey: .apps)
        var seen = Set<String>()
        var apps: [AppNoteSet] = []
        for var set in raw where apps.count < Self.maxApps {
            guard let name = try? PersonalLine.clean(set.name, limit: Self.maxNameChars) else { continue }
            set.name = name
            set.notes = Array(set.notes.compactMap { try? PersonalLine.clean($0, limit: Self.maxNoteChars) }.prefix(Self.maxNotes))
            guard seen.insert(set.id).inserted else { continue }
            apps.append(set)
        }
        self.apps = apps
    }
}

/// The app notes, kept in `app-notes.json` in the private data folder.
public final class AppNotesStore: @unchecked Sendable {
    // @unchecked: all mutable state is behind `lock`.
    static let fileName = "app-notes.json"

    private let file: PersonalFile<AppNotesBook>
    private let lock = NSLock()
    private var book = AppNotesBook()
    private var unreadable = false

    /// `directory` nil keeps the notes in this process only.
    public init(directory: DataDirectory?) {
        file = PersonalFile(directory: directory, name: Self.fileName)
        reload()
    }

    public func reload() {
        lock.lock()
        defer { lock.unlock() }
        // In memory only, the contents are all there is.
        guard !file.inMemory else { return }
        switch file.load() {
        case .success(let b):
            book = b ?? AppNotesBook()
            unreadable = false
        case .failure:
            book = AppNotesBook()
            unreadable = true
        }
    }

    public var current: AppNotesBook {
        lock.lock()
        defer { lock.unlock() }
        return book
    }

    public var isUnreadable: Bool {
        lock.lock()
        defer { lock.unlock() }
        return unreadable
    }

    /// Adds an app without notes (or finds it); returns its id.
    @discardableResult
    public func addApp(bundleID: String?, name: String) throws(PersonalDataError) -> String {
        let name = try PersonalLine.clean(name, limit: AppNotesBook.maxNameChars)
        let bundle = bundleID.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        let set = AppNoteSet(bundleID: bundle, name: name)
        try change { b throws(PersonalDataError) in
            guard b[set.id] == nil else { return }
            guard b.apps.count < AppNotesBook.maxApps else { throw .full(limit: AppNotesBook.maxApps) }
            b.apps.append(set)
        }
        return set.id
    }

    /// Removes an app and all its notes.
    public func removeApp(_ id: String) throws(PersonalDataError) {
        try change { b in b.apps.removeAll { $0.id == id } }
    }

    /// Adds one note (one line) to an app that was added before.
    public func addNote(_ text: String, to id: String) throws(PersonalDataError) {
        let note = try PersonalLine.clean(text, limit: AppNotesBook.maxNoteChars)
        try change { b throws(PersonalDataError) in
            guard let i = b.apps.firstIndex(where: { $0.id == id }) else { return }
            guard !b.apps[i].notes.contains(note) else { throw .duplicate }
            guard b.apps[i].notes.count < AppNotesBook.maxNotes else { throw .full(limit: AppNotesBook.maxNotes) }
            b.apps[i].notes.append(note)
        }
    }

    /// Removes the note at `index` of an app.
    public func removeNote(at index: Int, from id: String) throws(PersonalDataError) {
        try change { b in
            guard let i = b.apps.firstIndex(where: { $0.id == id }), b.apps[i].notes.indices.contains(index) else { return }
            b.apps[i].notes.remove(at: index)
        }
    }

    /// Removes every app and note, also a file that did not read.
    public func clear() throws(PersonalDataError) {
        lock.lock()
        defer { lock.unlock() }
        try file.remove()
        book = AppNotesBook()
        unreadable = false
    }

    private func change(_ edit: (inout AppNotesBook) throws(PersonalDataError) -> Void) throws(PersonalDataError) {
        lock.lock()
        defer { lock.unlock() }
        guard !unreadable else { throw .unreadable }
        var copy = book
        try edit(&copy)
        guard copy != book else { return }
        try file.save(copy)
        book = copy
    }
}
