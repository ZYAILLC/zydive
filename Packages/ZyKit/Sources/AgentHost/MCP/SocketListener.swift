import Foundation

/// Accepts connections on a Unix domain socket on its own thread, until
/// `stop()`. Each accepted descriptor goes to `onConnection`, which owns it.
final class SocketListener: @unchecked Sendable {
    // @unchecked: `fd`, `wake` and `running` are behind `lock`; the accept
    // thread only reads the descriptors it was started with.
    private let lock = NSLock()
    private let path: String
    private let onConnection: @Sendable (Int32) -> Void
    private var fd: Int32 = -1
    private var wake: (read: Int32, write: Int32) = (-1, -1)
    private var running = false
    private var done: DispatchSemaphore?

    init(path: String, onConnection: @escaping @Sendable (Int32) -> Void) {
        self.path = path
        self.onConnection = onConnection
    }

    var isRunning: Bool { lock.withLock { running } }

    func start() throws {
        try lock.withLock {
            guard !running else { return }
            let listenFD = try UnixSocket.listen(path)
            var pipeFDs: [Int32] = [-1, -1]
            guard pipe(&pipeFDs) == 0 else {
                let e = errno
                close(listenFD)
                unlink(path)
                throw SocketError.system(operation: "pipe", errno: e)
            }
            fd = listenFD
            wake = (pipeFDs[0], pipeFDs[1])
            running = true
            let finished = DispatchSemaphore(value: 0)
            done = finished
            let (listening, wakeRead) = (listenFD, pipeFDs[0])
            let handler = onConnection
            let thread = Thread {
                Self.acceptLoop(listening, wake: wakeRead, handler)
                finished.signal()
            }
            thread.name = "mcp.accept"
            thread.start()
        }
    }

    /// Stops accepting, waits for the accept thread to end, and removes the
    /// socket file. Connections already accepted stay open.
    func stop() {
        let state: (Int32, (Int32, Int32), DispatchSemaphore?)? = lock.withLock {
            guard running else { return nil }
            running = false
            defer {
                fd = -1
                wake = (-1, -1)
                done = nil
            }
            return (fd, wake, done)
        }
        guard let (listenFD, pipeFDs, finished) = state else { return }
        var byte: UInt8 = 1
        _ = write(pipeFDs.1, &byte, 1)
        finished?.wait()
        close(listenFD)
        close(pipeFDs.0)
        close(pipeFDs.1)
        var st = stat()
        if lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFSOCK { unlink(path) }
    }

    private static func acceptLoop(_ fd: Int32, wake: Int32, _ handler: @Sendable (Int32) -> Void) {
        var fds = [pollfd(fd: fd, events: Int16(POLLIN), revents: 0), pollfd(fd: wake, events: Int16(POLLIN), revents: 0)]
        while true {
            fds[0].revents = 0
            fds[1].revents = 0
            let n = poll(&fds, 2, -1)
            if n < 0 {
                if errno == EINTR { continue }
                return
            }
            if fds[1].revents != 0 { return }
            guard fds[0].revents & Int16(POLLIN) != 0 else {
                if fds[0].revents != 0 { return }
                continue
            }
            let client = accept(fd, nil, nil)
            if client < 0 { continue }
            var on: Int32 = 1
            _ = setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            _ = fcntl(client, F_SETFD, FD_CLOEXEC)
            handler(client)
        }
    }
}

/// One accepted connection: a reader thread delivers lines in order to an
/// async stream; a writer thread sends what `send` queues (`OutgoingWriter`),
/// so a peer that stops reading never holds the sender. `close()` can be
/// called from anywhere and never waits for a write in progress; the
/// descriptor is closed once neither thread uses it any more.
final class SocketConnection: @unchecked Sendable {
    // @unchecked: `open`, `readerDone`, `writerDone` and the descriptor's
    // lifetime are behind `lock`, which is never held across a read or a
    // write.
    private let lock = NSLock()
    private let fd: Int32
    private var open = true
    private var readerDone = false
    private var writerDone = false
    private var writer: OutgoingWriter?
    let lines: AsyncStream<Data>

    init(fd: Int32, maxPending: Int = OutgoingWriter.defaultMaxPending) {
        self.fd = fd
        let (stream, continuation) = AsyncStream<Data>.makeStream(bufferingPolicy: .unbounded)
        lines = stream
        writer = OutgoingWriter(fd: fd, kind: .socket, name: "mcp.write", maxPending: maxPending) { [self] _ in
            writerEnded()
        }
        let thread = Thread { [self] in
            let reader = LineReader(fd: fd)
            while let line = reader.next() { continuation.yield(line) }
            continuation.finish()
            readerEnded()
        }
        thread.name = "mcp.connection"
        thread.start()
    }

    /// Queues one line and returns at once; false once the connection is
    /// closed. A peer that leaves too much unread is cut off.
    @discardableResult
    func send(_ data: Data) -> Bool {
        let w: OutgoingWriter? = lock.withLock { open ? writer : nil }
        guard let w else { return false }
        if w.send(data) { return true }
        close()
        return false
    }

    /// Bytes queued for the peer and not yet written.
    var pendingBytes: Int { lock.withLock { writer }?.pendingBytes ?? 0 }

    /// Ends the connection at once: the reader sees the end, a write in
    /// progress stops, and the descriptor is closed when both are done.
    func close() {
        let w: OutgoingWriter? = lock.withLock {
            guard open else { return nil }
            open = false
            shutdown(fd, SHUT_RDWR)
            return writer
        }
        w?.close()
    }

    /// The reader thread ended: nothing reads any more, so the connection
    /// ends.
    private func readerEnded() {
        close()
        lock.withLock {
            readerDone = true
            closeIfUnused()
        }
    }

    private func writerEnded() {
        close()
        lock.withLock {
            writerDone = true
            writer = nil
            closeIfUnused()
        }
    }

    /// Under `lock`.
    private func closeIfUnused() {
        guard readerDone, writerDone, fd >= 0 else { return }
        Darwin.close(fd)
    }
}
