// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// One remembered item: a request the user made, or a preference they stated.
public struct MemoryEntry: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case request, preference
    }

    public var id: UUID
    public var kind: Kind
    public var text: String
    public var at: Date

    public init(id: UUID = UUID(), kind: Kind, text: String, at: Date) {
        self.id = id
        self.kind = kind
        self.text = text
        self.at = at
    }
}

/// What `memory.json` holds: newest first in each list.
public struct MemoryContents: Codable, Hashable, Sendable {
    public var version = 1
    public var requests: [MemoryEntry] = []
    public var preferences: [MemoryEntry] = []

    public init() {}

    public var isEmpty: Bool { requests.isEmpty && preferences.isEmpty }

    enum CodingKeys: String, CodingKey {
        case version, requests, preferences
    }

    /// A version this build does not know does not read (and is then never
    /// overwritten, except by "clear"). A hand-edited file keeps only what
    /// the caps allow; an entry that mentions a secret is dropped.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        guard version == 1 else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: c, debugDescription: "unknown version")
        }
        func read(_ key: CodingKeys, _ kind: MemoryEntry.Kind, max: Int) throws -> [MemoryEntry] {
            let raw = try c.decodeIfPresent([MemoryEntry].self, forKey: key) ?? []
            return Array(
                raw.compactMap { e -> MemoryEntry? in
                    guard e.kind == kind, let text = MemoryText.clean(e.text) else { return nil }
                    return MemoryEntry(id: e.id, kind: kind, text: text, at: e.at)
                }
                .prefix(max))
        }
        requests = try read(.requests, .request, max: MemoryStore.maxRequests)
        preferences = try read(.preferences, .preference, max: MemoryStore.maxPreferences)
    }
}

/// Which requests memory may keep: only the user's own words, typed or
/// spoken, with memory on. Never a dry run, never during onboarding, and
/// never anything another AI tool, Antigravity, the realtime model or a
/// saved routine asked for: those are not the user speaking now.
public enum MemoryPolicy {
    public static func remembers(origin: RequestOrigin, mode: RunMode, enabled: Bool, onboarding: Bool) -> Bool {
        guard enabled, !onboarding, mode != .dryRun else { return false }
        switch origin {
        case .user: return true
        case .routine, .externalTool, .agy, .liveModel: return false
        }
    }
}

/// A small local memory of the user's recent requests and stated
/// preferences: the latest 12 of each, 200 characters each, kept in
/// `memory.json` in the private data folder (0600, written atomically).
///
/// It reaches the model only as context, under a header that says these
/// are preferences that never override the safety rules; the safety gate
/// never reads it. Viewable, deletable one by one and clearable in Settings.
public final class MemoryStore: @unchecked Sendable {
    // @unchecked: all mutable state is behind `lock`.
    public static let maxRequests = 12
    public static let maxPreferences = 12
    public static let maxEntryChars = MemoryText.maxChars
    /// At most this much memory text goes to the model with a task.
    public static let maxContextChars = 1500
    static let fileName = "memory.json"

    private let file: PersonalFile<MemoryContents>
    private let lock = NSLock()
    private var contents = MemoryContents()
    private var unreadable = false

    /// `directory` nil keeps memory in this process only.
    public init(directory: DataDirectory?) {
        file = PersonalFile(directory: directory, name: Self.fileName)
        reload()
    }

    /// Reads the file again (after another part of the app changed it).
    public func reload() {
        lock.lock()
        defer { lock.unlock() }
        // In memory only, the contents are all there is.
        guard !file.inMemory else { return }
        switch file.load() {
        case .success(let c):
            contents = c ?? MemoryContents()
            unreadable = false
        case .failure:
            contents = MemoryContents()
            unreadable = true
        }
    }

    public var current: MemoryContents {
        lock.lock()
        defer { lock.unlock() }
        return contents
    }

    /// The saved file is there but did not read; only `clear` replaces it.
    public var isUnreadable: Bool {
        lock.lock()
        defer { lock.unlock() }
        return unreadable
    }

    /// Keeps `request` (and the preference it states, if any) when the
    /// policy allows it and it mentions no secret. Returns whether anything
    /// was kept.
    @discardableResult
    public func record(
        _ request: String, origin: RequestOrigin, mode: RunMode, enabled: Bool, onboarding: Bool, at now: Date = Date()
    ) throws(PersonalDataError) -> Bool {
        guard MemoryPolicy.remembers(origin: origin, mode: mode, enabled: enabled, onboarding: onboarding) else {
            return false
        }
        // A secret anywhere in the request: nothing of it is kept.
        guard let text = MemoryText.clean(request) else { return false }
        let preference = MemoryText.statedPreference(in: request).flatMap(MemoryText.clean)
        return try change { c in
            Self.push(&c.requests, MemoryEntry(kind: .request, text: text, at: now), max: Self.maxRequests)
            if let preference {
                Self.push(&c.preferences, MemoryEntry(kind: .preference, text: preference, at: now), max: Self.maxPreferences)
            }
            return true
        }
    }

    /// Forgets one entry.
    public func remove(_ id: UUID) throws(PersonalDataError) {
        _ = try change { c in
            c.requests.removeAll { $0.id == id }
            c.preferences.removeAll { $0.id == id }
            return true
        }
    }

    /// Forgets everything, also a file that did not read.
    public func clear() throws(PersonalDataError) {
        lock.lock()
        defer { lock.unlock() }
        try file.remove()
        contents = MemoryContents()
        unreadable = false
    }

    /// The memory lines for the model, oldest first (the context keeps the
    /// latest lines when it has to cut): every preference, then as many
    /// recent requests as fit, `maxContextChars` in all.
    public func contextLines() -> [String] {
        Self.contextLines(current)
    }

    static let requestLabel = "Asked before: "
    static let preferenceLabel = "Preference: "

    static func contextLines(_ c: MemoryContents) -> [String] {
        // Most useful first: preferences, then the newest requests.
        let ordered =
            c.preferences.map { (preferenceLabel, $0.text) } + c.requests.map { (requestLabel, $0.text) }
        var kept: [String] = []
        var used = 0
        for (label, text) in ordered where kept.count < ContextBuilder.Limits.memoryItems {
            let room = ContextBuilder.Limits.memoryChars - label.count
            let line = label + PlainText.cap(PlainText.note(text), room - 1)
            let size = line.unicodeScalars.count + 1
            if used + size > maxContextChars { break }
            kept.append(line)
            used += size
        }
        return kept.reversed()
    }

    // MARK: inside

    /// Applies `edit` to a copy and saves it; the copy replaces the contents
    /// only once saved.
    private func change(_ edit: (inout MemoryContents) -> Bool) throws(PersonalDataError) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !unreadable else { throw .unreadable }
        var copy = contents
        guard edit(&copy), copy != contents else { return false }
        try file.save(copy)
        contents = copy
        return true
    }

    /// Puts `entry` first, dropping an older entry with the same text
    /// (ignoring case) and anything past `max`.
    private static func push(_ list: inout [MemoryEntry], _ entry: MemoryEntry, max: Int) {
        list.removeAll { $0.text.caseInsensitiveCompare(entry.text) == .orderedSame }
        list.insert(entry, at: 0)
        if list.count > max { list.removeLast(list.count - max) }
    }
}
