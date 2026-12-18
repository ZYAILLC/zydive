import Foundation

/// Why a private file or folder could not be used.
public enum StorageError: Error, Hashable, Sendable {
    /// A file name with a path separator, `..`, a leading dot or control
    /// characters. Names are fixed by the app, never taken from outside.
    case invalidName
    /// The path exists but is not a plain folder (a file, or a symbolic link
    /// that could point the data somewhere else).
    case notADirectory
    /// The path is a symbolic link or not a regular file.
    case notARegularFile
    /// The folder or file belongs to another user.
    case notOwned
    /// A system call failed with this `errno`; `operation` names the call.
    case system(operation: String, errno: Int32)
}

/// Private files: folders are 0700, files 0600, owned by this user, never
/// reached through a symbolic link, and written atomically (a reader sees
/// the old content or the new, never a mix).
public enum SecureFiles {
    public static let directoryMode: mode_t = 0o700
    public static let fileMode: mode_t = 0o600

    /// Creates `directory` (and missing parents) as 0700, or tightens an
    /// existing one to 0700. Refuses a symbolic link, a file and a folder
    /// owned by someone else.
    public static func prepareDirectory(_ directory: URL) throws {
        let path = directory.path(percentEncoded: false)
        var st = stat()
        if lstat(path, &st) != 0 {
            guard errno == ENOENT else { throw StorageError.system(operation: "lstat", errno: errno) }
            let parent = directory.deletingLastPathComponent()
            if parent.path(percentEncoded: false) != path {
                var pst = stat()
                if lstat(parent.path(percentEncoded: false), &pst) != 0 {
                    // Parents are ordinary folders (`Application Support`,
                    // `Logs`); only the last component is private.
                    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
                }
            }
            if mkdir(path, directoryMode) != 0, errno != EEXIST {
                throw StorageError.system(operation: "mkdir", errno: errno)
            }
            guard lstat(path, &st) == 0 else { throw StorageError.system(operation: "lstat", errno: errno) }
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR else { throw StorageError.notADirectory }
        guard st.st_uid == getuid() else { throw StorageError.notOwned }
        if (st.st_mode & 0o7777) != directoryMode {
            guard chmod(path, directoryMode) == 0 else { throw StorageError.system(operation: "chmod", errno: errno) }
        }
    }

    /// Writes `data` to `url` atomically with mode 0600: a new file next to
    /// it is written, flushed to disk and renamed over the old one. The
    /// folder must already be prepared. A symbolic link at `url` is replaced,
    /// never followed.
    public static func writeAtomically(_ data: Data, to url: URL) throws {
        let folder = url.deletingLastPathComponent()
        let temp = folder.appending(path: ".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let tempPath = temp.path(percentEncoded: false)
        let fd = open(tempPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, fileMode)
        guard fd >= 0 else { throw StorageError.system(operation: "open", errno: errno) }
        var failure: StorageError?
        if fchmod(fd, fileMode) != 0 { failure = .system(operation: "fchmod", errno: errno) }
        if failure == nil { failure = writeAll(fd, data) }
        if failure == nil, fsync(fd) != 0 { failure = .system(operation: "fsync", errno: errno) }
        close(fd)
        if failure == nil, rename(tempPath, url.path(percentEncoded: false)) != 0 {
            failure = .system(operation: "rename", errno: errno)
        }
        if let failure {
            unlink(tempPath)
            throw failure
        }
    }

    /// The content of the regular file at `url`, or nil when there is none.
    /// A symbolic link or another user's file is refused. A file that is
    /// readable by others is tightened to 0600 first.
    public static func read(_ url: URL) throws -> Data? {
        let path = url.path(percentEncoded: false)
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            if errno == ENOENT { return nil }
            if errno == ELOOP { throw StorageError.notARegularFile }
            throw StorageError.system(operation: "open", errno: errno)
        }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw StorageError.system(operation: "fstat", errno: errno) }
        guard (st.st_mode & S_IFMT) == S_IFREG else { throw StorageError.notARegularFile }
        guard st.st_uid == getuid() else { throw StorageError.notOwned }
        if (st.st_mode & 0o777) != fileMode, fchmod(fd, fileMode) != 0 {
            throw StorageError.system(operation: "fchmod", errno: errno)
        }
        var out = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n < 0 {
                if errno == EINTR { continue }
                throw StorageError.system(operation: "read", errno: errno)
            }
            if n == 0 { break }
            out.append(contentsOf: buffer[0..<n])
        }
        return out
    }

    /// Opens `url` for appending, creating it as 0600. Refuses a symbolic
    /// link. The caller closes the returned descriptor.
    public static func openForAppend(_ url: URL) throws -> Int32 {
        let fd = open(url.path(percentEncoded: false), O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, fileMode)
        guard fd >= 0 else {
            if errno == ELOOP { throw StorageError.notARegularFile }
            throw StorageError.system(operation: "open", errno: errno)
        }
        var st = stat()
        if fstat(fd, &st) != 0 || (st.st_mode & S_IFMT) != S_IFREG || st.st_uid != getuid() {
            close(fd)
            throw StorageError.notARegularFile
        }
        if (st.st_mode & 0o777) != fileMode, fchmod(fd, fileMode) != 0 {
            let e = errno
            close(fd)
            throw StorageError.system(operation: "fchmod", errno: e)
        }
        return fd
    }

    /// Writes all of `data` to `fd`; nil on success.
    static func writeAll(_ fd: Int32, _ data: Data) -> StorageError? {
        data.withUnsafeBytes { raw -> StorageError? in
            guard var p = raw.baseAddress else { return nil }
            var left = raw.count
            while left > 0 {
                let n = Darwin.write(fd, p, left)
                if n < 0 {
                    if errno == EINTR { continue }
                    return .system(operation: "write", errno: errno)
                }
                left -= n
                p += n
            }
            return nil
        }
    }

    /// Whether `name` is a plain file name the app may use inside a private
    /// folder: no separators, no `..`, no leading dot, no control characters.
    public static func isPlainName(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= 200, !name.hasPrefix(".") else { return false }
        return !name.unicodeScalars.contains { $0 == "/" || $0 == ":" || $0 == "\\" || $0.value < 0x20 || $0.value == 0x7F }
    }
}
