import Foundation

/// The app's private data folder, `~/Library/Application Support/<name>/`:
/// memory, app notes, saved tasks, custom words and history live here.
///
/// The folder is 0700 and every file 0600 (`SecureFiles`); files are
/// replaced atomically, so a crash in the middle of a save leaves the old
/// content. File names are fixed by the app (`isPlainName`), never paths.
public struct DataDirectory: Sendable, Hashable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// The standard folder for this user (`Brand.dataDirectory`).
    public static func standard(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> DataDirectory {
        DataDirectory(url: Brand.dataDirectory(home: home))
    }

    /// Creates the folder as 0700, or tightens it.
    public func prepare() throws {
        try SecureFiles.prepareDirectory(url)
    }

    /// The file `name` inside the folder.
    public func file(_ name: String) throws -> URL {
        guard SecureFiles.isPlainName(name) else { throw StorageError.invalidName }
        return url.appending(path: name, directoryHint: .notDirectory)
    }

    /// Replaces `name` with `data` (0600, atomic).
    public func write(_ data: Data, to name: String) throws {
        let target = try file(name)
        try prepare()
        try SecureFiles.writeAtomically(data, to: target)
    }

    /// The content of `name`, or nil when the file does not exist.
    public func read(_ name: String) throws -> Data? {
        try SecureFiles.read(try file(name))
    }

    /// Saves `value` as JSON (sorted keys, so equal values give equal files).
    public func writeJSON<T: Encodable>(_ value: T, to name: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        try write(try encoder.encode(value), to: name)
    }

    /// Reads JSON saved by `writeJSON`; nil when the file does not exist.
    /// Throws when the file is there but does not decode, so the caller can
    /// decide not to overwrite something it does not understand.
    public func readJSON<T: Decodable>(_ type: T.Type, from name: String) throws -> T? {
        guard let data = try read(name) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(T.self, from: data)
    }

    /// Deletes `name`; nothing happens when it does not exist.
    public func remove(_ name: String) throws {
        let target = try file(name)
        if unlink(target.path(percentEncoded: false)) != 0, errno != ENOENT {
            throw StorageError.system(operation: "unlink", errno: errno)
        }
    }

    /// The plain files in the folder (no temporary files), sorted by name.
    public func fileNames() throws -> [String] {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
        return names.filter(SecureFiles.isPlainName).sorted()
    }
}

/// "Delete all local data" in About: the data folder, the log folder and the
/// saved settings. Keychain items (keys and sign-in tokens) are removed by
/// the providers' own sign-out paths, not here.
public enum LocalDataEraser {
    /// Removes both folders with everything in them and resets `settings`
    /// (when given) to the defaults. A folder that does not exist is fine.
    /// A symbolic link in place of a folder is removed itself, never followed.
    public static func eraseAll(data: DataDirectory, logs: URL, settings: SettingsStore?) throws {
        for folder in [data.url, logs] {
            let path = folder.path(percentEncoded: false)
            var st = stat()
            guard lstat(path, &st) == 0 else {
                if errno == ENOENT { continue }
                throw StorageError.system(operation: "lstat", errno: errno)
            }
            if (st.st_mode & S_IFMT) == S_IFLNK {
                if unlink(path) != 0 { throw StorageError.system(operation: "unlink", errno: errno) }
                continue
            }
            try FileManager.default.removeItem(at: folder)
        }
        settings?.eraseAll()
    }
}
