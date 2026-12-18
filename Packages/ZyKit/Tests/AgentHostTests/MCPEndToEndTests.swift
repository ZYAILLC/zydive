import AppCore
import Foundation
import TestSupport
import Testing

@testable import AgentHost

/// An independent MCP client talks to the server over its Unix socket: it
/// connects, lists the tools, looks (a fake frame), acts (a recording input
/// backend) after the user allowed it in the island, and is refused without
/// a token, with a revoked token and as another user.
@Suite(.serialized) struct MCPEndToEndTests {
    @Test func aClientListsLooksAndActsOnlyAfterTheUserAllows() async throws {
        try await withRig(MCPRig()) { rig in
                    let token = try await rig.start(label: "Claude Code")
            let frame = await rig.showFinder()

            let client = try MiniClient(path: rig.socketPath)
            client.hello(token: token)

            // Legacy handshake, then the tool list.
            let initialized = await client.initialize()
            #expect(initialized?.result?["protocolVersion"] as? String == "2025-06-18")
            let list = await client.reply(client.send("tools/list"))
            let names = Set(((list?.result?["tools"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String })
            #expect(names == ["zydive_look", "zydive_act", "zydive_ask", "zydive_say", "zydive_draw", "zydive_done"])

            // Look: the masked frame as an image block, the app and the table as text.
            let look = try #require(await client.reply(client.call("zydive_look", modern: false)))
            #expect(look.images == [frame.jpeg])
            #expect(look.text.contains("Finder"))
            #expect(look.text.contains("#1 button \"Save\""))
            #expect(!look.isError)

            // Act: the user is asked in the island before anything happens.
            let act = client.call("zydive_act", ["lines": ["click 140 112"]], modern: false)
            let request = try #require(await rig.answerConfirm(.allow))
            #expect(request.preview?.hasPrefix("Claude Code: click 140 112") == true)
            #expect(request.appName == "Finder")
            let acted = try #require(await client.reply(act))
            #expect(acted.text.contains("1. click 140 112: done (the user allowed it)"))
            #expect(rig.input.performedLines == ["click 140 112"])
            #expect(rig.input.performed.first?.target.pid == RigApp.finderPID)
            #expect(rig.events.confirms.count == 1)
        }
    }

    @Test func nothingRunsWhileTheConfirmationWaitsOrWhenTheUserDeclines() async throws {
        try await withRig(MCPRig()) { rig in
                    let token = try await rig.start()
            await rig.showFinder()
            let client = try MiniClient(path: rig.socketPath)
            client.hello(token: token)
            _ = await client.reply(client.call("zydive_look"))

            let act = client.call("zydive_act", ["lines": ["click 140 112", "press cmd+s"]])
            #expect(await realTimeUntil { rig.users.waitingCount == 1 })
            #expect(rig.input.calls.isEmpty)
            #expect(client.find(act) == nil)
            // The tool cannot answer for the user: replies, made-up methods
            // and a second hello change nothing.
            let request = try #require(rig.events.confirms.first)
            client.sendRaw(["jsonrpc": "2.0", "id": act, "result": ["answer": "allow"]])
            client.sendRaw(["jsonrpc": "2.0", "id": 99, "result": ["id": request.id.uuidString, "answer": "allow"]])
            let made = client.send("island/confirm", ["id": request.id.uuidString, "answer": "allow"], modern: true)
            #expect(await client.reply(made)?.errorCode == -32601)
            client.hello(token: token)
            #expect(rig.users.waitingCount == 1)
            #expect(rig.input.calls.isEmpty)
            _ = await rig.answerConfirm(.refuse)
            let reply = try #require(await client.reply(act))
            #expect(reply.text.contains("1. click 140 112: declined by the user"))
            #expect(reply.text.contains("2. press: not run"))
            #expect(reply.isError)
            #expect(rig.input.calls.isEmpty)
        }
    }

    @Test func aLineTheGateAsksAboutIsAskedOnceNotTwice() async throws {
        try await withRig(MCPRig()) { rig in
                    let token = try await rig.start()
            await rig.showFinder()
            let client = try MiniClient(path: rig.socketPath)
            client.hello(token: token)
            _ = await client.reply(client.call("zydive_look"))

            let act = client.call("zydive_act", ["lines": ["click #2"]])
            let request = try #require(await rig.answerConfirm(.allow))
            #expect(request.kind == .send)
            #expect(request.target == "Send")
            let reply = try #require(await client.reply(act))
            #expect(reply.text.contains("done"))
            #expect(rig.events.confirms.count == 1)
            #expect(rig.input.performedLines == ["press #2"])
        }
    }

    @Test func refusedWithoutATokenOrWithAWrongOne() async throws {
        try await withRig(MCPRig()) { rig in
                    _ = try await rig.start()
            await rig.showFinder()
            for presented in [nil, "zyd_" + String(repeating: "A", count: 43), "not-a-token"] as [String?] {
                let client = try MiniClient(path: rig.socketPath)
                client.hello(token: presented)
                for id in [client.send("server/discover", modern: true), client.call("zydive_look"),
                    client.call("zydive_act", ["lines": ["click 1 1"]])]
                {
                    let r = await client.reply(id)
                    #expect(r?.errorCode == -32001, "token \(presented ?? "none")")
                    #expect(r?.errorMessage?.contains("access token") == true)
                }
            }
            // A connection that skips the hello is refused the same way.
            let rude = try MiniClient(path: rig.socketPath)
            let r = await rude.reply(rude.send("tools/list", modern: true))
            #expect(r?.errorCode == -32001)
            #expect(rig.input.calls.isEmpty)
            #expect(rig.events.confirms.isEmpty)
            #expect(rig.events.connected.isEmpty)
        }
    }

    @Test func aRevokedTokenIsRefusedAtOnceEvenOnAnOpenConnection() async throws {
        try await withRig(MCPRig()) { rig in
                    let token = try await rig.start()
            let info = try #require(try await rig.tokens.list().first)
            let client = try MiniClient(path: rig.socketPath)
            client.hello(token: token)
            #expect(await client.reply(client.send("tools/list", modern: true))?.result != nil)

            try await rig.tokens.revoke(id: info.id)
            #expect(await client.reply(client.send("tools/list", modern: true))?.errorCode == -32001)
            // A new connection with it is refused too.
            let again = try MiniClient(path: rig.socketPath)
            again.hello(token: token)
            #expect(await again.reply(again.send("tools/list", modern: true))?.errorCode == -32001)
        }
    }

    @Test func revokingThroughTheHostEndsItsConnections() async throws {
        try await withRig(MCPRig()) { rig in
                    let token = try await rig.start()
            let other = try await rig.tokens.issue(label: "Other").token
            let info = try #require(try await rig.tokens.list().first { $0.label == "Test Tool" })
            let a = try MiniClient(path: rig.socketPath)
            a.hello(token: token)
            let b = try MiniClient(path: rig.socketPath)
            b.hello(token: other)
            #expect(await a.reply(a.send("tools/list", modern: true))?.result != nil)
            #expect(await b.reply(b.send("tools/list", modern: true))?.result != nil)
            try await rig.host.revoke(tokenID: info.id)
            #expect(await realTimeUntil { a.ended })
            #expect(!b.ended)
            #expect(await b.reply(b.send("tools/list", modern: true))?.result != nil)
        }
    }

    @Test func aProcessOfAnotherUserIsDisconnectedBeforeAnythingIsRead() async throws {
        try await withRig(MCPRig(credentials: { _ in PeerCredentials(uid: getuid() &+ 1, gid: getgid(), pid: 1) })) { rig in
                    let token = try await rig.start()
            let client = try MiniClient(path: rig.socketPath)
            client.hello(token: token)
            let id = client.send("tools/list", modern: true)
            #expect(await realTimeUntil { client.ended })
            #expect(client.find(id) == nil)
            #expect(await rig.host.connectionCount == 0)
            #expect(rig.events.connected.isEmpty)
        }
    }

    @Test func unreadablePeerCredentialsAreRefusedToo() async throws {
        try await withRig(MCPRig(credentials: { _ in nil })) { rig in
                    let token = try await rig.start()
            let client = try MiniClient(path: rig.socketPath)
            client.hello(token: token)
            _ = client.send("tools/list", modern: true)
            #expect(await realTimeUntil { client.ended })
            #expect(client.received.isEmpty)
        }
    }

    @Test func offByDefaultAndTurningItOffEndsConnections() async throws {
        try await withRig(MCPRig()) { rig in
                    #expect(!rig.host.isEnabled)
            #expect(await !rig.host.isListening)
            #expect(!FileManager.default.fileExists(atPath: rig.socketPath))
            #expect(throws: MiniClient.Failure.self) { try MiniClient(path: rig.socketPath) }

            let token = try await rig.start()
            let client = try MiniClient(path: rig.socketPath)
            client.hello(token: token)
            #expect(await client.reply(client.send("tools/list", modern: true))?.result != nil)
            try await rig.host.setEnabled(false)
            #expect(await realTimeUntil { client.ended })
            #expect(!FileManager.default.fileExists(atPath: rig.socketPath))
            #expect(throws: MiniClient.Failure.self) { try MiniClient(path: rig.socketPath) }
        }
    }

    @Test func theSocketIsPrivateToTheUser() async throws {
        try await withRig(MCPRig()) { rig in
                    _ = try await rig.start()
            var st = stat()
            #expect(lstat(rig.socketPath, &st) == 0)
            #expect(st.st_mode & S_IFMT == S_IFSOCK)
            #expect(st.st_mode & 0o777 == 0o600)
            #expect(st.st_uid == getuid())
            let dir = rig.host.socketURL.deletingLastPathComponent().path(percentEncoded: false)
            #expect(lstat(dir, &st) == 0)
            #expect(st.st_mode & 0o777 == 0o700)
        }
    }

    @Test func theStopSwitchEndsACallWaitingForTheUserAndBlocksNewActions() async throws {
        try await withRig(MCPRig()) { rig in
                    let token = try await rig.start()
            await rig.showFinder()
            let client = try MiniClient(path: rig.socketPath)
            client.hello(token: token)
            _ = await client.reply(client.call("zydive_look"))

            let act = client.call("zydive_act", ["lines": ["click 140 112"]])
            #expect(await realTimeUntil { rig.users.waitingCount == 1 })
            await rig.stopSwitch.stop(.doubleEscape)
            let reply = try #require(await client.reply(act))
            #expect(reply.isError)
            #expect(reply.text.contains("stopped"))
            #expect(rig.users.waitingCount == 0)
            #expect(rig.input.performed.isEmpty)

            // Until the user starts again, nothing acts and nothing is asked.
            let again = try #require(await client.reply(client.call("zydive_act", ["lines": ["click 140 112"]])))
            #expect(again.isError)
            #expect(again.text.contains("stopped"))
            #expect(rig.events.confirms.count == 1)

            rig.stopSwitch.rearm()
            let third = client.call("zydive_act", ["lines": ["click 140 112"]])
            _ = try #require(await rig.answerConfirm(.allow, count: 2))
            #expect(await client.reply(third)?.isError == false)
            #expect(rig.input.performedLines == ["click 140 112"])
        }
    }

    @Test func aCancelledCallGetsNoReplyAndItsConfirmationIsWithdrawn() async throws {
        try await withRig(MCPRig()) { rig in
                    let token = try await rig.start()
            await rig.showFinder()
            let client = try MiniClient(path: rig.socketPath)
            client.hello(token: token)
            _ = await client.reply(client.call("zydive_look"))
            let act = client.call("zydive_act", ["lines": ["click 140 112"]])
            #expect(await realTimeUntil { rig.users.waitingCount == 1 })
            client.notify("notifications/cancelled", ["requestId": act, "reason": "user changed their mind"])
            #expect(await realTimeUntil { rig.users.waitingCount == 0 })
            // A later request is answered, the cancelled one never.
            #expect(await client.reply(client.send("tools/list", modern: true))?.result != nil)
            #expect(client.find(act) == nil)
            #expect(rig.input.calls.isEmpty)
        }
    }

    @Test func modernRequestsCarryTheirVersionAndUnknownVersionsAreNamed() async throws {
        try await withRig(MCPRig()) { rig in
                    let token = try await rig.start()
            let client = try MiniClient(path: rig.socketPath)
            client.hello(token: token)
            let discover = try #require(await client.reply(client.send("server/discover", modern: true)))
            #expect((discover.result?["supportedVersions"] as? [String])?.first == "2026-07-28")
            #expect(discover.result?["resultType"] as? String == "complete")

            let old = client.send(
                "tools/list", ["_meta": ["io.modelcontextprotocol/protocolVersion": "1900-01-01"]])
            let refused = try #require(await client.reply(old))
            #expect(refused.errorCode == -32022)
            #expect(((refused["error"] as? [String: Any])?["data"] as? [String: Any])?["requested"] as? String == "1900-01-01")

            // Without _meta and without a handshake: refused, naming the versions.
            let bare = try #require(await client.reply(client.send("tools/list")))
            #expect(bare.errorCode == -32602)
            #expect(bare.errorMessage?.contains("2026-07-28") == true)
            // ping belongs to the handshake generation only.
            #expect(await client.reply(client.send("ping", modern: true))?.errorCode == -32601)
            #expect(await client.reply(client.send("no/such", modern: true))?.errorCode == -32601)
        }
    }
}

extension MCPEndToEndTests {
    @Test func batchesFromTwoToolsNeverInterleave() async throws {
        try await withRig(MCPRig()) { rig in
            let token = try await rig.start()
            await rig.showFinder()
            let a = try MiniClient(path: rig.socketPath)
            a.hello(token: token)
            let b = try MiniClient(path: rig.socketPath)
            b.hello(token: token)
            _ = await a.reply(a.call("zydive_look"))
            _ = await b.reply(b.call("zydive_look"))

            let first = a.call("zydive_act", ["lines": ["click 140 112", "scroll 100 100 0 3"]])
            #expect(await realTimeUntil { rig.users.waitingCount == 1 })
            let second = b.call("zydive_act", ["lines": ["click 500 500"]])
            _ = try #require(await rig.answerConfirm(.allow, count: 1))
            _ = try #require(await rig.answerConfirm(.allow, count: 2))
            #expect(rig.events.confirms[1].preview?.contains("scroll") == true)
            #expect(await a.reply(first)?.isError == false)
            _ = try #require(await rig.answerConfirm(.allow, count: 3))
            #expect(rig.events.confirms[2].preview?.contains("click 500 500") == true)
            #expect(await b.reply(second)?.isError == false)
            #expect(rig.input.performedLines == ["click 140 112", "scroll 100 100 0 3", "click 500 500"])
        }
    }

    @Test func captureIsLetGoWhenTheLastToolLeaves() async throws {
        try await withRig(MCPRig()) { rig in
            let token = try await rig.start()
            await rig.showFinder()
            var a: MiniClient? = try MiniClient(path: rig.socketPath)
            a?.hello(token: token)
            _ = await a?.reply(a!.call("zydive_look"))
            #expect(rig.warmUps.withLock { $0 } == 1)
            #expect(rig.coolDowns.withLock { $0 } == 0)
            a = nil  // closes the socket
            #expect(await realTimeUntil { rig.coolDowns.withLock { $0 } == 1 })
            #expect(rig.events.all.contains { if case .disconnected = $0 { true } else { false } })
        }
    }
}

enum RigApp {
    static let finderPID: pid_t = 4242
}
