import Foundation

/// Why a change to memory, app notes or common words was not made.
public enum PersonalDataError: Error, Hashable, Sendable {
    /// Nothing but spaces.
    case empty
    /// Longer than `limit` characters.
    case tooLong(limit: Int)
    /// The list already holds `limit` items.
    case full(limit: Int)
    /// The same item is already there.
    case duplicate
    /// The saved file is there but does not read (damaged, or written by a
    /// newer build). It is left as it is; only "clear" replaces it.
    case unreadable
    /// The file could not be written.
    case storage
}

/// One JSON file in the private data folder, or only memory when there is
/// no folder (the settings pictures, tests). Reads and writes are small and
/// synchronous; callers serialize them with their own lock.
struct PersonalFile<Contents: Codable & Sendable>: Sendable {
    let directory: DataDirectory?
    let name: String

    /// Kept in this process only: there is nothing to read back.
    var inMemory: Bool { directory == nil }

    /// The saved contents: nil when there is no file (or no folder);
    /// `unreadable` when the file is there but does not decode.
    func load() -> Result<Contents?, PersonalDataError> {
        guard let directory else { return .success(nil) }
        do {
            return .success(try directory.readJSON(Contents.self, from: name))
        } catch {
            return .failure(.unreadable)
        }
    }

    func save(_ contents: Contents) throws(PersonalDataError) {
        guard let directory else { return }
        do {
            try directory.writeJSON(contents, to: name)
        } catch {
            throw .storage
        }
    }

    func remove() throws(PersonalDataError) {
        guard let directory else { return }
        do {
            try directory.remove(name)
        } catch {
            throw .storage
        }
    }
}

/// One line of the user's own text for a list (an app note, a common
/// word): trimmed, line breaks and control characters folded to spaces.
enum PersonalLine {
    static func clean(_ text: String, limit: Int) throws(PersonalDataError) -> String {
        let line = PlainText.line(text).trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { throw .empty }
        guard line.count <= limit else { throw .tooLong(limit: limit) }
        return line
    }
}
