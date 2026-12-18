import Foundation
import Synchronization
import TestSupport
import Testing

@testable import AgentHost

/// The helper's relay between standard input and output and the app's socket.
@Suite(.serialized) struct MCPRelayTests {
    /// Runs the relay on its own thread with pipes for input and output.
    final class Run: @unchecked Sendable {
        let input: (read: Int32, write: Int32)
        let output: (read: Int32, write: Int32)
        let status = Locked<Int32?>(nil)
        let lines = Locked<[[String: Any]]>([])

        init(_ relay: MCPRelay) {
            var a: [Int32] = [0, 0]
            var b: [Int32] = [0, 0]
            var e: [Int32] = [0, 0]
            pipe(&a)
            pipe(&b)
            pipe(&e)
            // The helper ignores SIGPIPE; a write to a pipe whose reader is
            // gone must fail here too instead of ending the test process.
            for fd in [a[1], b[1], e[1]] { _ = fcntl(fd, F_SETNOSIGPIPE, 1) }
            input = (a[0], a[1])
            output = (b[0], b[1])
            let (inRead, outWrite, errWrite, errRead) = (a[0], b[1], e[1], e[0])
            let status = self.status
            Thread.detachNewThread {
                let code = relay.run(input: inRead, output: outWrite, errors: errWrite)
                close(inRead)
                close(outWrite)
                close(errWrite)
                close(errRead)
                status.withLock { $0 = code }
            }
            let lines = self.lines
            let outRead = b[0]
            Thread.detachNewThread {
                var buffer = Data()
                var chunk = [UInt8](repeating: 0, count: 4096)
                while true {
                    let n = chunk.withUnsafeMutableBytes { read(outRead, $0.baseAddress, $0.count) }
                    if n <= 0 { break }
                    buffer.append(contentsOf: chunk[0..<n])
                    while let nl = buffer.firstIndex(of: 0x0A) {
                        let line = Data(buffer[buffer.startIndex..<nl])
                        buffer.removeSubrange(buffer.startIndex...nl)
                        if let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                            lines.withLock { $0.append(o) }
                        }
                    }
                }
                close(outRead)
            }
        }

        func send(_ text: String) {
            let data = Data((text + "\n").utf8)
            _ = data.withUnsafeBytes { write(input.write, $0.baseAddress, $0.count) }
        }

        func endInput() { close(input.write) }

        func reply(_ id: Int) async -> [String: Any]? {
            _ = await realTimeUntil { self.lines.withLock { $0.contains { ($0["id"] as? Int) == id } } }
            return lines.withLock { $0.first { ($0["id"] as? Int) == id } }
        }

        func exitStatus() async -> Int32? {
            _ = await realTimeUntil { self.status.withLock { $0 } != nil }
            return status.withLock { $0 }
        }
    }

    @Test func withoutTheAppEveryRequestIsToldToOpenIt() async throws {
        let path = FileManager.default.temporaryDirectory.appending(path: "zmcp-none-\(UUID().uuidString.prefix(6)).sock")
            .path(percentEncoded: false)
        let run = Run(MCPRelay(socketPath: path, token: "zyd_x"))
        run.send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#)
        run.send(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        run.send(#"{"jsonrpc":"2.0","id":"b","method":"tools/list"}"#)
        let first = try #require(await run.reply(1))
        #expect(first.errorCode == -32002)
        #expect(first.errorMessage?.contains("ZyDive is not running") == true)
        run.endInput()
        #expect(await run.exitStatus() == 69)
        let all = run.lines.withLock { $0 }
        #expect(all.count == 2)  // the notification got no reply
        #expect(all.last?["id"] as? String == "b")
    }

    @Test func chineseMessagesWhenAsked() {
        let relay = MCPRelay(socketPath: "/nonexistent", token: nil, language: .simplifiedChinese)
        #expect(relay.unavailableMessage.contains("没有运行"))
        #expect(MCPRelay(socketPath: "/x", token: nil).unavailableMessage.hasPrefix("ZyDive is not running"))
    }

    @Test func theHelloCarriesTheTokenOnlyWhenSet() throws {
        let with = try JSONSerialization.jsonObject(with: MCPRelay(socketPath: "/x", token: "zyd_t").helloLine()) as? [String: Any]
        #expect(with?["method"] as? String == "zydive/hello")
        #expect((with?["params"] as? [String: Any])?["token"] as? String == "zyd_t")
        #expect(with?["id"] == nil)
        let without = try JSONSerialization.jsonObject(with: MCPRelay(socketPath: "/x", token: "").helloLine()) as? [String: Any]
        #expect((without?["params"] as? [String: Any])?["token"] == nil)
    }

    @Test func itRelaysBothWaysToTheRunningApp() async throws {
        try await withRig(MCPRig()) { rig in
                    let token = try await rig.start()
            let run = Run(MCPRelay(socketPath: rig.socketPath, token: token))
            run.send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#)
            let r = try #require(await run.reply(1))
            #expect((r["result"] as? [String: Any])?["protocolVersion"] as? String == "2025-11-25")
            run.send(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)
            #expect(await run.reply(2)?.result != nil)
            #expect(rig.events.connected.first?.label == "Test Tool")
            // The app goes away: later requests are told so instead of hanging.
            try await rig.host.setEnabled(false)
            run.send(#"{"jsonrpc":"2.0","id":3,"method":"tools/list"}"#)
            #expect(await run.reply(3)?.errorCode == -32002)
            run.endInput()
            #expect(await run.exitStatus() == 0)
        }
    }

    @Test func theKernelReportsThisUserForALocalPeer() throws {
        var fds: [Int32] = [0, 0]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        defer {
            close(fds[0])
            close(fds[1])
        }
        let peer = try #require(PeerCredentials.of(fds[0]))
        #expect(peer.uid == getuid())
        #expect(peer.pid == getpid())
        #expect(PeerPolicy().allows(peer))
        #expect(!PeerPolicy().allows(PeerCredentials(uid: getuid() &+ 1, gid: peer.gid, pid: peer.pid)))
        #expect(!PeerPolicy().allows(nil))
    }

    @Test func aStaleSocketIsReplacedButOtherFilesAreLeftAlone() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "zmcp-s-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appending(path: "a.sock").path(percentEncoded: false)
        // A plain file at the path: refused, untouched.
        FileManager.default.createFile(atPath: path, contents: Data("keep".utf8))
        #expect(throws: SocketError.notASocket) { try UnixSocket.listen(path) }
        #expect(FileManager.default.contents(atPath: path) == Data("keep".utf8))
        try FileManager.default.removeItem(atPath: path)
        // A live socket: refused; once closed (stale), replaced.
        let live = try UnixSocket.listen(path)
        #expect(throws: SocketError.inUse) { try UnixSocket.listen(path) }
        close(live)
        let again = try UnixSocket.listen(path)
        close(again)
        #expect(throws: SocketError.pathTooLong) { try UnixSocket.listen("/" + String(repeating: "x", count: 200)) }
    }
}
