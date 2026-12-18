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
/// async stream; writes are serialized. `close()` can be called from
/// anywhere; the descriptor is closed only once nothing reads or writes it.
final class SocketConnection: @unchecked Sendable {
    // @unchecked: `open` and the descriptor's lifetime are behind `lock`.
    private let lock = NSLock()
    private let fd: Int32
    private var open = true
    private var readerDone = false
    let lines: AsyncStream<Data>

    init(fd: Int32) {
        self.fd = fd
        let (stream, continuation) = AsyncStream<Data>.makeStream(bufferingPolicy: .unbounded)
        lines = stream
        let thread = Thread { [self] in
            let reader = LineReader(fd: fd)
            while let line = reader.next() { continuation.yield(line) }
            continuation.finish()
            readerEnded()
        }
        thread.name = "mcp.connection"
        thread.start()
    }

    /// Writes one line; false once the connection is closed.
    @discardableResult
    func send(_ data: Data) -> Bool {
        lock.withLock {
            guard open else { return false }
            return UnixSocket.writeAll(fd, data)
        }
    }

    /// Ends the connection: the reader sees the end at once and then
    /// closes the descriptor.
    func close() {
        lock.withLock {
            guard open else { return }
            open = false
            shutdown(fd, SHUT_RDWR)
        }
    }

    /// The reader thread ended: nothing reads any more, and no write can
    /// start once `open` is false, so the descriptor is closed here, once.
    private func readerEnded() {
        lock.withLock {
            guard !readerDone else { return }
            readerDone = true
            if open {
                open = false
                shutdown(fd, SHUT_RDWR)
            }
            Darwin.close(fd)
        }
    }
}
