import Foundation

/// An advisory file lock, so two processes of the app never refresh the
/// same rotating refresh token at once (the loser's token would be
/// "reused" and the account signed out). Inside one process the session
/// already lets only one refresh run.
///
/// Waiting polls a non-blocking `flock`, so no thread is parked while the
/// other process holds the lock, and a cancelled wait closes its descriptor.
struct RefreshFileLock: Sendable {
    let url: URL

    enum Failure: Error {
        case open(Int32)
        case lock(Int32)
    }

    /// The locked descriptor; pass it to `release`.
    func acquire() async throws -> Int32 {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure.open(errno) }
        do {
            while flock(fd, LOCK_EX | LOCK_NB) != 0 {
                let err = errno
                if err == EINTR { continue }
                guard err == EWOULDBLOCK else { throw Failure.lock(err) }
                try await Task.sleep(for: .milliseconds(20))
            }
        } catch {
            close(fd)
            throw error
        }
        return fd
    }

    static func release(_ fd: Int32) {
        flock(fd, LOCK_UN)
        close(fd)
    }
}
