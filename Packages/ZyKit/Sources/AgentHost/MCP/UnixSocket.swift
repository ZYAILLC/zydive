import Foundation

/// A Unix domain socket call failed.
public enum SocketError: Error, Hashable, Sendable {
    /// The path does not fit in `sockaddr_un` (103 bytes).
    case pathTooLong
    /// Something that is not a socket sits at the path; it is left alone.
    case notASocket
    /// Another process already serves this path.
    case inUse
    /// A system call failed with this `errno`.
    case system(operation: String, errno: Int32)
}

/// The few POSIX socket calls the server and the helper make.
public enum UnixSocket {
    /// Longest path `sockaddr_un` holds, without the terminating zero.
    public static let maxPath = MemoryLayout.size(ofValue: sockaddr_un().sun_path) - 1

    static func address(_ path: String) throws(SocketError) -> sockaddr_un {
        let bytes = Array(path.utf8)
        guard !bytes.isEmpty, bytes.count <= maxPath else { throw .pathTooLong }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
            raw[bytes.count] = 0
        }
        return addr
    }

    /// A new stream socket that never raises SIGPIPE.
    static func make() throws(SocketError) -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw .system(operation: "socket", errno: errno) }
        var on: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        return fd
    }

    /// Connects to `path`. Throws `.system(operation: "connect", …)` with
    /// `ENOENT` or `ECONNREFUSED` when nobody serves it.
    public static func connect(_ path: String) throws(SocketError) -> Int32 {
        var addr = try address(path)
        let fd = try make()
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard rc == 0 else {
            let e = errno
            close(fd)
            throw .system(operation: "connect", errno: e)
        }
        return fd
    }

    /// Binds and listens on `path` with mode 0600; its folder must be
    /// private to the user (0700). A stale socket left by
    /// an earlier run is removed; anything else at the path is refused, and
    /// so is a socket another process still serves.
    static func listen(_ path: String, backlog: Int32 = 8) throws(SocketError) -> Int32 {
        var addr = try address(path)
        var st = stat()
        if lstat(path, &st) == 0 {
            guard (st.st_mode & S_IFMT) == S_IFSOCK, st.st_uid == getuid() else { throw .notASocket }
            if let fd = try? connect(path) {
                close(fd)
                throw .inUse
            }
            guard unlink(path) == 0 || errno == ENOENT else { throw .system(operation: "unlink", errno: errno) }
        }
        let fd = try make()
        // The umask is process-wide, so it is not narrowed here (other
        // threads create files meanwhile). Until the chmod below the socket
        // has the default mode, but it sits in a folder only this user can
        // enter (the caller prepares it as 0700).
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard rc == 0 else {
            let e = errno
            close(fd)
            throw .system(operation: "bind", errno: e)
        }
        guard chmod(path, 0o600) == 0 else {
            let e = errno
            close(fd)
            throw .system(operation: "chmod", errno: e)
        }
        guard Darwin.listen(fd, backlog) == 0 else {
            let e = errno
            close(fd)
            throw .system(operation: "listen", errno: e)
        }
        return fd
    }

    /// Writes all of `data`; false when the other end went away.
    @discardableResult
    public static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw -> Bool in
            guard var p = raw.baseAddress else { return true }
            var left = raw.count
            while left > 0 {
                let n = write(fd, p, left)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                left -= n
                p = p.advanced(by: n)
            }
            return true
        }
    }
}

/// Reads newline-delimited lines from a file descriptor, blocking.
/// A line longer than `maxLine` bytes ends the stream (`next()` returns nil
/// and `overflowed` is set): no MCP message of this server is that long.
public final class LineReader {
    public static let defaultMaxLine = 1 << 20

    private let fd: Int32
    private let maxLine: Int
    private var buffer = Data()
    private var chunk = [UInt8](repeating: 0, count: 64 * 1024)
    private var ended = false
    public private(set) var overflowed = false

    public init(fd: Int32, maxLine: Int = LineReader.defaultMaxLine) {
        self.fd = fd
        self.maxLine = maxLine
    }

    /// The next line without its line feed (and without a trailing CR);
    /// nil at the end of the stream. A last line without a line feed is
    /// returned too.
    public func next() -> Data? {
        while true {
            if let nl = buffer.firstIndex(of: 0x0A) {
                var line = buffer[buffer.startIndex..<nl]
                buffer.removeSubrange(buffer.startIndex...nl)
                if line.last == 0x0D { line = line.dropLast() }
                return Data(line)
            }
            if buffer.count > maxLine {
                overflowed = true
                ended = true
                buffer = Data()
                return nil
            }
            if ended {
                guard !buffer.isEmpty else { return nil }
                defer { buffer = Data() }
                return buffer
            }
            let n = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n < 0, errno == EINTR { continue }
            if n <= 0 {
                ended = true
                continue
            }
            buffer.append(contentsOf: chunk[0..<n])
        }
    }
}

/// Who is on the other end of a Unix socket, as the kernel reports it.
public struct PeerCredentials: Hashable, Sendable {
    public let uid: uid_t
    public let gid: gid_t
    /// Nil when the kernel did not say.
    public let pid: pid_t?

    public init(uid: uid_t, gid: gid_t, pid: pid_t?) {
        self.uid = uid
        self.gid = gid
        self.pid = pid
    }

    /// The credentials of the peer of a connected Unix socket; nil when
    /// they cannot be read (the connection is then refused).
    public static func of(_ fd: Int32) -> PeerCredentials? {
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0 else { return nil }
        var pid: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        let ok = getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0
        return PeerCredentials(uid: uid, gid: gid, pid: ok ? pid : nil)
    }
}

/// Which peers may talk to the server: processes of the user running the
/// app, nobody else. The socket's folder (0700) and file (0600) already keep
/// other users out; this check holds even if those were loosened.
public struct PeerPolicy: Sendable {
    public let ownUID: uid_t

    public init(ownUID: uid_t = getuid()) {
        self.ownUID = ownUID
    }

    /// Whether a peer with these credentials may connect. Unknown
    /// credentials are refused.
    public func allows(_ peer: PeerCredentials?) -> Bool {
        guard let peer else { return false }
        return peer.uid == ownUID
    }
}
