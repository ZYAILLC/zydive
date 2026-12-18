import AppCore
import Foundation
import TestSupport
import Testing

@testable import AgentHost

/// A peer that stops reading never holds the service: a large reply to a
/// tool that never reads stays queued on the connection's own writer, and
/// revoking its token, turning other AI tools off or the stop switch still
/// end the connection at once. The same for agy's standard input.
@Suite(.serialized) struct StalledPeerTests {
    /// A tool connected over the socket that sends but never reads.
    final class DeafClient: @unchecked Sendable {
        /// The socket, closed once by `deinit`, after the drain thread let go of it.
        let fd: Int32
        /// Signalled when the drain thread is done with `fd`.
        private let drains = Locked<[DispatchSemaphore]>([])

        init(path: String) throws {
            let s = socket(AF_UNIX, SOCK_STREAM, 0)
            // Nothing to close yet: a throw before `fd` is set runs no deinit.
            guard s >= 0 else { throw MiniClient.Failure.socket(errno) }
            fd = s
            var on: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            // As small a receive buffer as the system allows: the reply
            // fills it at once.
            var small: Int32 = 1024
            setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &small, socklen_t(MemoryLayout<Int32>.size))
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &addr.sun_path) { raw in
                for (i, b) in Array(path.utf8).enumerated() { raw[i] = b }
            }
            let rc = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            // deinit closes `fd`.
            guard rc == 0 else { throw MiniClient.Failure.connect(errno) }
        }

        deinit {
            shutdown(fd, SHUT_RDWR)
            for done in drains.withLock({ $0 }) { done.wait() }
            close(fd)
        }

        func send(_ object: [String: Any]) {
            var data = try! JSONSerialization.data(withJSONObject: object)
            data.append(0x0A)
            _ = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        }

        func hello(_ token: String) {
            send(["jsonrpc": "2.0", "method": "zydive/hello", "params": ["token": token]])
        }

        func look(id: Int) {
            send([
                "jsonrpc": "2.0", "id": id, "method": "tools/call",
                "params": [
                    "name": "zydive_look", "arguments": [String: Any](),
                    "_meta": ["io.modelcontextprotocol/protocolVersion": "2026-07-28"],
                ],
            ])
        }

        /// Reads everything left until the server's end; true when it ended
        /// within `seconds` (the client finally reads, to see the end).
        func drainsToEnd(seconds: Double) async -> Bool {
            let fd = self.fd
            var tv = timeval(tv_sec: 0, tv_usec: 200_000)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            let ended = Locked(false)
            let done = DispatchSemaphore(value: 0)
            drains.withLock { $0.append(done) }
            let thread = Thread {
                defer { done.signal() }
                var chunk = [UInt8](repeating: 0, count: 65536)
                let end = Date().addingTimeInterval(seconds)
                while Date() < end {
                    let n = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
                    if n == 0 {
                        ended.withLock { $0 = true }
                        return
                    }
                    if n < 0, errno != EAGAIN, errno != EINTR {
                        ended.withLock { $0 = true }
                        return
                    }
                }
            }
            thread.start()
            return await realTimeUntil(seconds: seconds + 1) { ended.withLock { $0 } }
        }
    }

    /// A screenshot far larger than every socket buffer.
    static let bigJPEG = Data(repeating: 0xAB, count: 6 << 20)

    /// Connects a deaf client, asks for a look and waits until its reply is
    /// stuck in the queue (the client reads nothing).
    static func stalled(_ rig: MCPRig) async throws -> DeafClient {
        let token = try await rig.start()
        await rig.showFinder(jpeg: bigJPEG)
        let client = try DeafClient(path: rig.socketPath)
        client.hello(token)
        client.look(id: 1)
        var waiting = false
        for _ in 0..<5000 where !waiting {
            waiting = await rig.host.pendingOutput > 0
            if !waiting { try? await Task.sleep(for: .milliseconds(1)) }
        }
        #expect(waiting, "the reply waits for the client")
        return client
    }

    /// Runs `body` and reports whether it returned within `seconds`.
    static func returns(within seconds: Double, _ body: @escaping @Sendable () async -> Void) async -> Bool {
        let done = Locked(false)
        Task {
            await body()
            done.withLock { $0 = true }
        }
        return await realTimeUntil(seconds: seconds) { done.withLock { $0 } }
    }

    @Test func revokingEndsAConnectionWhoseClientNeverReads() async throws {
        try await withRig(MCPRig()) { rig in
            let client = try await Self.stalled(rig)
            let info = try #require(try await rig.tokens.list().first)
            let host = rig.host
            #expect(await Self.returns(within: 3) { try? await host.revoke(tokenID: info.id) })
            #expect(await host.connectionCount == 0)
            #expect(await client.drainsToEnd(seconds: 5), "the connection is closed")
        }
    }

    @Test func turningOtherToolsOffEndsAConnectionWhoseClientNeverReads() async throws {
        try await withRig(MCPRig()) { rig in
            let client = try await Self.stalled(rig)
            let host = rig.host
            #expect(await Self.returns(within: 3) { try? await host.setEnabled(false) })
            #expect(await host.connectionCount == 0)
            #expect(await !host.isListening)
            #expect(await client.drainsToEnd(seconds: 5))
        }
    }

    @Test func theServiceStaysResponsiveForOtherToolsMeanwhile() async throws {
        try await withRig(MCPRig()) { rig in
            let deaf = try await Self.stalled(rig)
            // Another tool is served while the first one's reply waits.
            let other = try await rig.tokens.issue(label: "Other").token
            let client = try MiniClient(path: rig.socketPath)
            client.hello(token: other)
            #expect(await client.reply(client.send("tools/list", modern: true), seconds: 5)?.result != nil)
            // The stop switch reaches every connection too.
            let stop = rig.stopSwitch
            #expect(await Self.returns(within: 3) { await stop.trip(.stopButton)?.value })
            _ = deaf
        }
    }

    @Test func aPeerThatLeavesTooMuchUnreadIsCutOff() async throws {
        var p: [Int32] = [-1, -1]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &p) == 0)
        defer { close(p[1]) }
        // As the listener does for every accepted socket: a write racing the
        // close below must fail, not raise SIGPIPE in the test process.
        var on: Int32 = 1
        setsockopt(p[0], SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let connection = SocketConnection(fd: p[0], maxPending: 256 << 10)
        let chunk = Data(repeating: 0x41, count: 64 << 10)
        var refused = false
        for _ in 0..<64 where !refused { refused = !connection.send(chunk) }
        #expect(refused, "more than the limit unread is refused")
        #expect(!connection.send(chunk), "and the connection is closed")
    }

    @Test func writingToAChildThatNeverReadsNeitherBlocksNorHoldsClosing() async throws {
        // `sleep` never reads its standard input.
        let child = try ChildProcess.spawn(
            .init(executable: "/bin/sleep", arguments: ["30"], environment: [:], directory: nil))
        let started = Date()
        let big = Data(repeating: 0x7B, count: 4 << 20)
        #expect(child.write(big))
        #expect(child.write(big))
        child.closeInput()
        #expect(Date().timeIntervalSince(started) < 1, "queued, not written while the caller waits")
        #expect(!child.write(big), "closed")
        #expect(await child.stop(grace: 0.3).isEmpty)
    }
}
