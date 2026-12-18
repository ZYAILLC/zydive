import Foundation
import Synchronization

/// A program this app starts, in a process group of its own, with pipes for
/// its standard input, output and error. Nothing else of this app leaks
/// into it: every other descriptor is closed (`POSIX_SPAWN_CLOEXEC_DEFAULT`)
/// and its signal mask and handlers start from the defaults.
///
/// Ending it ends everything it started, and only that: its process group,
/// and every process that descends from it, also those that left the group
/// (`setsid`). Descendants are recorded while it runs (`observe`), so one
/// whose parent already ended is still found. A process is signalled only
/// after a fresh read of the process table shows it is the same process
/// (pid and start time), and the group only while the leader is not reaped
/// (so the group id cannot have been reused).
final class ChildProcess: Sendable {
    struct Spec: Sendable {
        var executable: String
        var arguments: [String]
        var environment: [String: String]
        var directory: String?
    }

    enum SpawnError: Error, Hashable, Sendable {
        case pipe(Int32)
        case spawn(Int32)
    }

    /// The child's pid, also its process group id.
    let pid: pid_t
    /// Standard output, line by line (line feed removed). A line longer
    /// than the reader's limit is dropped whole; the stream goes on.
    let output: AsyncStream<Data>
    /// Standard error, line by line.
    let errors: AsyncStream<Data>

    private struct State {
        /// Our end of its standard input, written by `writer`; -1 once
        /// closed.
        var input: Int32
        var writer: OutgoingWriter?
        var exit: Int32?
        var exited = false
        var reaped = false
        var waiters: [CheckedContinuation<Int32?, Never>] = []
        /// Every descendant seen while it ran.
        var family: [ProcessIdentity: ProcessEntry] = [:]
    }

    private let state: Mutex<State>
    private let started: ProcessStart?

    private init(pid: pid_t, input: Int32, output: Int32, errors: Int32, maxLine: Int) {
        self.pid = pid
        state = Mutex(State(input: input))
        started = ProcessTree.entry(pid)?.started
        self.output = Self.lines(of: output, maxLine: maxLine, name: "child.stdout")
        self.errors = Self.lines(of: errors, maxLine: 64 * 1024, name: "child.stderr")
    }

    /// Starts `spec.executable` (an absolute path; no `PATH` search).
    static func spawn(_ spec: Spec, maxLine: Int = 16 << 20) throws(SpawnError) -> ChildProcess {
        var fds: [[Int32]] = []
        for _ in 0..<3 {
            var p: [Int32] = [-1, -1]
            guard pipe(&p) == 0 else {
                let e = errno
                for q in fds { q.forEach { close($0) } }
                throw .pipe(e)
            }
            fds.append(p)
        }
        let (stdinR, stdinW) = (fds[0][0], fds[0][1])
        let (stdoutR, stdoutW) = (fds[1][0], fds[1][1])
        let (stderrR, stderrW) = (fds[2][0], fds[2][1])
        // Our ends never reach another child of this app.
        for fd in [stdinW, stdoutR, stderrR] { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        // Writing to a child that went away is an error, not SIGPIPE.
        _ = fcntl(stdinW, F_SETNOSIGPIPE, 1)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, stdinR, 0)
        posix_spawn_file_actions_adddup2(&actions, stdoutW, 1)
        posix_spawn_file_actions_adddup2(&actions, stderrW, 2)
        if let dir = spec.directory { posix_spawn_file_actions_addchdir(&actions, dir) }

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        posix_spawnattr_setflags(&attributes, Int16(flags))
        posix_spawnattr_setpgroup(&attributes, 0)
        var all = sigset_t()
        sigfillset(&all)
        posix_spawnattr_setsigdefault(&attributes, &all)
        var none = sigset_t()
        sigemptyset(&none)
        posix_spawnattr_setsigmask(&attributes, &none)

        let argv = [spec.executable] + spec.arguments
        let envp = spec.environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        var pid: pid_t = 0
        let rc = withCStrings(argv) { a in
            withCStrings(envp) { e in posix_spawn(&pid, spec.executable, &actions, &attributes, a, e) }
        }
        for fd in [stdinR, stdoutW, stderrW] { close(fd) }
        guard rc == 0 else {
            for fd in [stdinW, stdoutR, stderrR] { close(fd) }
            throw .spawn(rc)
        }
        let child = ChildProcess(pid: pid, input: stdinW, output: stdoutR, errors: stderrR, maxLine: maxLine)
        child.watchExit()
        return child
    }

    // MARK: input

    /// Queues `data` for its standard input and returns at once; a writer
    /// thread writes it, so a child that stops reading never holds the
    /// caller. False once that input is closed, or when the child left too
    /// much unread.
    @discardableResult
    func write(_ data: Data) -> Bool {
        let writer = state.withLock { s -> OutgoingWriter? in
            guard s.input >= 0 else { return nil }
            if s.writer == nil {
                let fd = s.input
                s.writer = OutgoingWriter(fd: fd, kind: .pipe, name: "child.stdin") { _ in close(fd) }
            }
            return s.writer
        }
        return writer?.send(data) ?? false
    }

    /// Closes its standard input (end of the session for agy), at once,
    /// also while a write waits for the child to read: what it did not
    /// take yet is dropped.
    func closeInput() {
        let (fd, writer) = state.withLock { s -> (Int32, OutgoingWriter?) in
            defer {
                s.input = -1
                s.writer = nil
            }
            return (s.input, s.writer)
        }
        guard fd >= 0 else { return }
        // With a writer, the writer closes the descriptor when it ends.
        if let writer { writer.close() } else { close(fd) }
    }

    // MARK: exit

    /// True once the child itself ended (its children may still run).
    var hasExited: Bool { state.withLock { $0.exited } }

    /// Exit status once it ended: the exit code, or minus the signal that
    /// ended it.
    var exitStatus: Int32? { state.withLock { $0.exit } }

    /// Waits until the child itself ended.
    func waitForExit() async -> Int32? {
        await withCheckedContinuation { (c: CheckedContinuation<Int32?, Never>) in
            let done: Int32?? = state.withLock { s in
                if s.exited { return .some(s.exit) }
                s.waiters.append(c)
                return nil
            }
            if let done { c.resume(returning: done) }
        }
    }

    /// Waits for the child without reaping it, so its pid and group id stay
    /// ours until `reap()`.
    private func watchExit() {
        let pid = self.pid
        let thread = Thread { [self] in
            var info = siginfo_t()
            var rc: Int32
            repeat {
                rc = waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT)
            } while rc != 0 && errno == EINTR
            let status: Int32? =
                rc != 0 ? nil : (info.si_code == CLD_EXITED ? info.si_status : -info.si_status)
            let waiters = state.withLock { s -> [CheckedContinuation<Int32?, Never>] in
                s.exited = true
                s.exit = status
                defer { s.waiters = [] }
                return s.waiters
            }
            for w in waiters { w.resume(returning: status) }
        }
        thread.name = "child.wait"
        thread.start()
    }

    /// Reaps the ended child. After this its group is no longer signalled.
    private func reap() {
        let reap = state.withLock { s -> Bool in
            guard s.exited, !s.reaped else { return false }
            s.reaped = true
            return true
        }
        guard reap else { return }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0, errno == EINTR {}
    }

    // MARK: the family

    /// Records every process that now descends from the child or is in its
    /// group. Cheap enough to call often (one read of the process table).
    func observe() {
        let table = ProcessTree.snapshot()
        observe(table)
    }

    private func observe(_ table: [ProcessEntry]) {
        state.withLock { s in
            let roots = Set([pid] + s.family.keys.map(\.pid))
            for e in ProcessTree.family(of: roots, group: s.reaped ? nil : pid, in: table) where e.pid != pid {
                // A process that started before the child cannot be its
                // descendant: its pid was reused by an older listing.
                if let started, (e.started.seconds, e.started.microseconds) < (started.seconds, started.microseconds) {
                    continue
                }
                s.family[e.identity] = e
            }
        }
    }

    /// The child (until it ended) and every recorded descendant still
    /// running, by a fresh read of the process table.
    func living() -> [ProcessEntry] {
        let table = ProcessTree.snapshot()
        observe(table)
        let (family, exited) = state.withLock { ($0.family, $0.exited) }
        return table.filter { e in
            guard !e.zombie else { return false }
            if e.pid == pid { return !exited }
            return family[e.identity] != nil
        }
    }

    /// Sends `sig` to the child's group (while the leader is not reaped)
    /// and to every recorded descendant outside the group that is still the
    /// same process.
    func signalAll(_ sig: Int32) {
        let live = living()
        let reaped = state.withLock { $0.reaped }
        if !reaped { _ = kill(-pid, sig) }
        for e in live where e.pid != pid && (reaped || e.pgid != pid) {
            _ = kill(e.pid, sig)
        }
    }

    /// Ends the child and everything it started: SIGINT, then SIGTERM after
    /// `grace` seconds, then SIGKILL after another `grace`. Returns the
    /// pids still running after that (none, normally).
    func stop(grace: Double) async -> [pid_t] {
        for (sig, wait) in [(SIGINT, grace), (SIGTERM, grace), (SIGKILL, max(grace, 2))] {
            if living().isEmpty { break }
            signalAll(sig)
            if await allEnded(within: wait) { break }
        }
        return finishUp()
    }

    /// After the child was asked to end (its input closed): waits up to
    /// `wait` seconds for it, then ends whatever is left of it or of what it
    /// started (SIGTERM, then SIGKILL after `grace`). Returns the pids still
    /// running after that (none, normally).
    func finish(wait: Double, grace: Double) async -> [pid_t] {
        if await childEnded(within: wait), await allEnded(within: min(grace, 0.5)) {
            return finishUp()
        }
        for (sig, wait) in [(SIGTERM, grace), (SIGKILL, max(grace, 2))] {
            if living().isEmpty { break }
            signalAll(sig)
            if await allEnded(within: wait) { break }
        }
        return finishUp()
    }

    private func finishUp() -> [pid_t] {
        if hasExited { reap() }
        return living().map(\.pid).sorted()
    }

    private func childEnded(within seconds: Double) async -> Bool {
        await poll(seconds) { self.hasExited }
    }

    private func allEnded(within seconds: Double) async -> Bool {
        await poll(seconds) { self.hasExited && self.living().isEmpty }
    }

    /// Real time: these wait for real processes to end.
    private func poll(_ seconds: Double, _ condition: @Sendable () -> Bool) async -> Bool {
        let end = DispatchTime.now().uptimeNanoseconds + UInt64(max(0, seconds) * 1e9)
        while true {
            if condition() { return true }
            if DispatchTime.now().uptimeNanoseconds >= end { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: reading

    private static func lines(of fd: Int32, maxLine: Int, name: String) -> AsyncStream<Data> {
        let (stream, continuation) = AsyncStream<Data>.makeStream(bufferingPolicy: .unbounded)
        let thread = Thread {
            var buffer = Data()
            var skipping = false
            var chunk = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                let n = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
                if n < 0, errno == EINTR { continue }
                if n <= 0 { break }
                var part = chunk[0..<n][...]
                while let nl = part.firstIndex(of: 0x0A) {
                    if !skipping {
                        buffer.append(contentsOf: part[part.startIndex..<nl])
                        if buffer.last == 0x0D { buffer.removeLast() }
                        continuation.yield(buffer)
                    }
                    buffer = Data()
                    skipping = false
                    part = part[(nl + 1)...]
                }
                if !skipping {
                    buffer.append(contentsOf: part)
                    if buffer.count > maxLine {
                        buffer = Data()
                        skipping = true
                    }
                }
            }
            if !skipping, !buffer.isEmpty { continuation.yield(buffer) }
            close(fd)
            continuation.finish()
        }
        thread.name = name
        thread.start()
        return stream
    }
}

/// Runs `body` with `strings` as a NULL-terminated C array.
private func withCStrings<R>(_ strings: [String], _ body: (UnsafePointer<UnsafeMutablePointer<CChar>?>) -> R) -> R {
    var pointers: [UnsafeMutablePointer<CChar>?] = strings.map { strdup($0) }
    pointers.append(nil)
    defer { for p in pointers { free(p) } }
    return pointers.withUnsafeBufferPointer { body($0.baseAddress!) }
}
