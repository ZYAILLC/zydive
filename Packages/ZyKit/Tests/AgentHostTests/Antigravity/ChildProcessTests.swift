import Foundation
import TestSupport
import Testing

@testable import AgentHost

/// Starting and ending a child and everything it starts.
@Suite(.serialized) struct ChildProcessTests {
    static func sh(_ script: String, env: [String: String] = [:], dir: String? = nil) throws -> ChildProcess {
        try ChildProcess.spawn(.init(executable: "/bin/sh", arguments: ["-c", script], environment: env, directory: dir))
    }

    static func lines(_ child: ChildProcess) async -> [String] {
        var out: [String] = []
        for await l in child.output { out.append(String(decoding: l, as: UTF8.self)) }
        return out
    }

    @Test func itGetsOnlyItsEnvironmentFolderAndPipes() async throws {
        // A descriptor of this process without close-on-exec, at a high
        // number, must not reach the child. F_DUPFD takes the lowest free
        // number from 77 up: never one another test is using (dup2 onto a
        // fixed number would close and replace that test's socket).
        let opened = open("/dev/null", O_RDONLY)
        #expect(opened >= 0)
        let fd = fcntl(opened, F_DUPFD, 77)
        close(opened)
        #expect(fd >= 77)
        defer { if fd >= 0 { close(fd) } }
        let dir = FileManager.default.temporaryDirectory.path(percentEncoded: false)
        let script = """
            import os, sys
            print(os.getcwd())
            print(os.environ.get("ZY_A", "") + "|" + os.environ.get("HOME", ""))
            try:
                os.fstat(\(fd))
                print("open")
            except OSError:
                print("closed")
            print(os.getpgid(0) == os.getpid())
            """
        let child = try ChildProcess.spawn(
            .init(executable: "/usr/bin/python3", arguments: ["-I", "-c", script], environment: ["ZY_A": "one"], directory: dir))
        let out = await Self.lines(child)
        #expect(await child.waitForExit() == 0)
        #expect(out.count == 4)
        #expect(out.first.map { Self.realpath($0) } == Self.realpath(dir))
        #expect(out.dropFirst().first == "one|")
        #expect(out.dropFirst(2).first == "closed", "descriptor \(fd) leaked")
        #expect(out.dropFirst(3).first == "True", "own process group")
        #expect(await child.finish(wait: 1, grace: 0.3).isEmpty)
    }

    /// The canonical path (`/var` and `/private/var` are the same folder).
    static func realpath(_ path: String) -> String {
        guard let r = Darwin.realpath(path, nil) else { return path }
        defer { free(r) }
        return String(cString: r)
    }

    @Test func anOverlongLineIsDroppedAndTheNextOneComes() async throws {
        let child = try ChildProcess.spawn(
            .init(
                executable: "/usr/bin/python3",
                arguments: ["-I", "-c", "import sys; sys.stdout.write('x' * 300000 + '\\nok\\n')"], environment: [:],
                directory: nil), maxLine: 100_000)
        #expect(await Self.lines(child) == ["ok"])
        #expect(await child.finish(wait: 2, grace: 0.3).isEmpty)
    }

    @Test func stopEndsTheGroupAndChildrenThatLeftIt() async throws {
        // The child ignores SIGINT and SIGTERM and starts one process in its
        // group and one in a session of its own.
        let script = """
            import os, signal, subprocess, sys, time
            signal.signal(signal.SIGINT, signal.SIG_IGN)
            signal.signal(signal.SIGTERM, signal.SIG_IGN)
            a = subprocess.Popen(["/bin/sleep", "300"])
            b = subprocess.Popen(["/bin/sleep", "301"], start_new_session=True)
            print(a.pid, b.pid, flush=True)
            time.sleep(300)
            """
        let child = try ChildProcess.spawn(
            .init(executable: "/usr/bin/python3", arguments: ["-I", "-c", script], environment: [:], directory: nil))
        var it = child.output.makeAsyncIterator()
        let first = String(decoding: try #require(await it.next()), as: UTF8.self)
        let kids = first.split(separator: " ").compactMap { pid_t($0) }
        #expect(kids.count == 2)
        child.observe()
        #expect(kids.allSatisfy(isRunning))
        let left = await child.stop(grace: 0.3)
        #expect(left.isEmpty)
        #expect(await stillRunning(kids + [child.pid]).isEmpty)
        #expect(child.exitStatus == -SIGKILL)
    }

    @Test func finishEndsWhatAChildLeftBehindWhenItExited() async throws {
        let child = try Self.sh("/bin/sleep 300 & echo $!; exit 0")
        var it = child.output.makeAsyncIterator()
        let kid = try #require(await it.next().flatMap { pid_t(String(decoding: $0, as: UTF8.self)) })
        #expect(await child.waitForExit() == 0)
        #expect(isRunning(kid))
        #expect(await child.finish(wait: 1, grace: 0.3).isEmpty)
        #expect(await stillRunning([kid]).isEmpty)
    }
}
