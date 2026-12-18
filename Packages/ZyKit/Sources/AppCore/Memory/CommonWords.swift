import Foundation

/// The user's common words: names and terms they say often, handed to the
/// on-device speech recognizer as context words before anything else (see
/// the speech vocabulary). They stay on this Mac and are never sent to a
/// model or logged. Kept in `common-words.json` in the private data folder.
public final class CommonWordsStore: @unchecked Sendable {
    // @unchecked: all mutable state is behind `lock`.
    public static let maxWords = 50
    /// Recognizers handle short phrases best.
    public static let maxWordChars = 40
    static let fileName = "common-words.json"

    struct Contents: Codable, Hashable, Sendable {
        var version = 1
        var words: [String] = []

        init(words: [String] = []) {
            self.words = words
        }

        enum CodingKeys: String, CodingKey {
            case version, words
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
            guard version == 1 else {
                throw DecodingError.dataCorruptedError(forKey: .version, in: c, debugDescription: "unknown version")
            }
            var out: [String] = []
            for raw in try c.decodeIfPresent([String].self, forKey: .words) ?? [] where out.count < CommonWordsStore.maxWords {
                guard let word = try? PersonalLine.clean(raw, limit: CommonWordsStore.maxWordChars),
                    !out.contains(where: { $0.caseInsensitiveCompare(word) == .orderedSame })
                else { continue }
                out.append(word)
            }
            words = out
        }
    }

    private let file: PersonalFile<Contents>
    private let lock = NSLock()
    private var contents = Contents()
    private var unreadable = false

    /// `directory` nil keeps the words in this process only.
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
        case .success(let c):
            contents = c ?? Contents()
            unreadable = false
        case .failure:
            contents = Contents()
            unreadable = true
        }
    }

    /// The words, in the order they were added. Read on every recording, so
    /// a change applies to the next one.
    public var words: [String] {
        lock.lock()
        defer { lock.unlock() }
        return contents.words
    }

    public var isUnreadable: Bool {
        lock.lock()
        defer { lock.unlock() }
        return unreadable
    }

    /// Adds every word in `text`, split at commas, "、" and line breaks
    /// ("Lin Yue, Xcode, 飞书"). Words already there are skipped. Nothing is
    /// added when one of them is too long or the list would overflow.
    /// Returns the words added.
    @discardableResult
    public func add(_ text: String) throws(PersonalDataError) -> [String] {
        let pieces = text.split { ",，、;；\n\r".contains($0) }.map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !pieces.isEmpty else { throw .empty }
        var cleaned: [String] = []
        for piece in pieces {
            cleaned.append(try PersonalLine.clean(piece, limit: Self.maxWordChars))
        }
        lock.lock()
        defer { lock.unlock() }
        guard !unreadable else { throw .unreadable }
        var copy = contents
        var added: [String] = []
        for word in cleaned where !copy.words.contains(where: { $0.caseInsensitiveCompare(word) == .orderedSame }) {
            copy.words.append(word)
            added.append(word)
        }
        guard !added.isEmpty else { throw .duplicate }
        guard copy.words.count <= Self.maxWords else { throw .full(limit: Self.maxWords) }
        try file.save(copy)
        contents = copy
        return added
    }

    public func remove(_ word: String) throws(PersonalDataError) {
        lock.lock()
        defer { lock.unlock() }
        guard !unreadable else { throw .unreadable }
        var copy = contents
        copy.words.removeAll { $0 == word }
        guard copy != contents else { return }
        try file.save(copy)
        contents = copy
    }

    /// Removes every word, also a file that did not read.
    public func clear() throws(PersonalDataError) {
        lock.lock()
        defer { lock.unlock() }
        try file.remove()
        contents = Contents()
        unreadable = false
    }
}
