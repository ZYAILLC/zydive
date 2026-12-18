import Foundation

/// Writes to a descriptor on a thread of its own, so the sender never
/// waits for the other end to read.
///
/// `send` only queues and returns at once: an actor or a cooperative thread
/// that replies to a peer that stopped reading is never held. The writer
/// thread writes without blocking (`MSG_DONTWAIT` on a socket, `O_NONBLOCK`
/// on a pipe) and waits in `poll` for room or for `close()`, so `close()`
/// ends it at once from any thread, whatever is still queued: what was not
/// written yet is dropped.
///
/// More than `maxPending` bytes waiting means the peer is not reading at
/// all: `send` then refuses, and the owner should end the connection.
/// The writer never closes the descriptor; `onEnd` tells the owner when it
/// no longer touches it.
final class OutgoingWriter: @unchecked Sendable {
    enum Kind: Sendable {
        /// A connected socket that another thread also reads (its flags are
        /// left alone; writes use `MSG_DONTWAIT`).
        case socket
        /// The write end of a pipe that only this writer uses (made
        /// non-blocking).
        case pipe
    }

    /// Bytes queued and not yet written above which `send` refuses.
    static let defaultMaxPending = 32 << 20

    // @unchecked: `queue`, `pending`, `closed` and `ended` are behind
    // `condition`; the thread owns the descriptors while it runs.
    private let condition = NSCondition()
    private let fd: Int32
    private let kind: Kind
    private let maxPending: Int
    private let wake: (read: Int32, write: Int32)
    private var queue: [Data] = []
    private var pending = 0
    private var closed = false
    private var ended = false
    private let onEnd: @Sendable (_ failed: Bool) -> Void

    /// - Parameter onEnd: called once, on the writer thread, when it stopped
    ///   using `fd`: after `close()`, or when a write failed (`failed` true:
    ///   the other end went away).
    init(
        fd: Int32, kind: Kind, name: String, maxPending: Int = OutgoingWriter.defaultMaxPending,
        onEnd: @escaping @Sendable (_ failed: Bool) -> Void = { _ in }
    ) {
        self.fd = fd
        self.kind = kind
        self.maxPending = maxPending
        self.onEnd = onEnd
        var p: [Int32] = [-1, -1]
        if pipe(&p) == 0 {
            for d in p {
                _ = fcntl(d, F_SETFD, FD_CLOEXEC)
                _ = fcntl(d, F_SETFL, fcntl(d, F_GETFL) | O_NONBLOCK)
            }
        }
        wake = (p[0], p[1])
        if kind == .pipe { _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) }
        let thread = Thread { [self] in run() }
        thread.name = name
        thread.start()
    }

    /// Queues `data`; false once closed, or when the peer has not taken
    /// `maxPending` bytes already.
    @discardableResult
    func send(_ data: Data) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        guard !closed, !ended else { return false }
        guard pending + data.count <= maxPending else { return false }
        queue.append(data)
        pending += data.count
        condition.signal()
        return true
    }

    /// Bytes queued and not yet written.
    var pendingBytes: Int {
        condition.lock()
        defer { condition.unlock() }
        return pending
    }

    /// Stops writing at once, from any thread; never waits for the writer.
    func close() {
        condition.lock()
        let first = !closed
        closed = true
        queue = []
        // Under the lock: once the writer has ended it closes the wake pipe,
        // and a write then would hit a closed (or reused) descriptor. The
        // pipe is non-blocking, so this never waits.
        if first, !ended, wake.write >= 0 {
            var byte: UInt8 = 1
            _ = Darwin.write(wake.write, &byte, 1)
        }
        condition.signal()
        condition.unlock()
    }

    var isClosed: Bool {
        condition.lock()
        defer { condition.unlock() }
        return closed || ended
    }

    // MARK: the writer thread

    private func run() {
        var failed = false
        while true {
            condition.lock()
            while queue.isEmpty, !closed { condition.wait() }
            if closed {
                condition.unlock()
                break
            }
            let data = queue.removeFirst()
            condition.unlock()
            if !write(data) {
                failed = !isClosed
                break
            }
            condition.lock()
            pending = max(0, pending - data.count)
            condition.unlock()
        }
        condition.lock()
        ended = true
        closed = true
        queue = []
        pending = 0
        if wake.read >= 0 { Darwin.close(wake.read) }
        if wake.write >= 0 { Darwin.close(wake.write) }
        condition.unlock()
        onEnd(failed)
    }

    /// Writes all of `data`, waiting in `poll` for room; false when the
    /// other end went away or `close()` was called.
    private func write(_ data: Data) -> Bool {
        data.withUnsafeBytes { raw -> Bool in
            guard var p = raw.baseAddress else { return true }
            var left = raw.count
            while left > 0 {
                if isClosed { return false }
                let n: Int =
                    switch kind {
                    case .socket: Darwin.send(fd, p, left, MSG_DONTWAIT)
                    case .pipe: Darwin.write(fd, p, left)
                    }
                if n > 0 {
                    left -= n
                    p = p.advanced(by: n)
                    continue
                }
                if n < 0, errno == EINTR { continue }
                guard n < 0, errno == EAGAIN || errno == EWOULDBLOCK else { return false }
                guard waitForRoom() else { return false }
            }
            return true
        }
    }

    /// Waits until the descriptor takes more bytes; false when `close()`
    /// was called or the descriptor failed.
    private func waitForRoom() -> Bool {
        var fds = [
            pollfd(fd: fd, events: Int16(POLLOUT), revents: 0),
            pollfd(fd: wake.read, events: Int16(POLLIN), revents: 0),
        ]
        while true {
            fds[0].revents = 0
            fds[1].revents = 0
            let n = poll(&fds, wake.read >= 0 ? 2 : 1, -1)
            if n < 0 {
                if errno == EINTR { continue }
                return false
            }
            if fds[1].revents != 0 { return false }
            if fds[0].revents & Int16(POLLOUT) != 0 { return true }
            if fds[0].revents & Int16(POLLERR | POLLHUP | POLLNVAL) != 0 { return false }
        }
    }
}
