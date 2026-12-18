import AppCore
import Foundation
import TestSupport
import Testing

@testable import AgentHost

/// One-time admissions: refused until bound, only for descendants of the
/// started process, never after the run.
@Suite(.serialized) struct HostedAccessTests {
    @Test func anAdmissionNeedsTheBoundProcessOrADescendant() throws {
        let family = Locked<Set<pid_t>>([])
        let access = HostedAccess(lineage: { pid, root in root == 700 && family.withLock { $0.contains(pid) } })
        let t = try access.open(label: "Antigravity", imagesShown: true)
        #expect(t.reference.hasPrefix("zyh_") && t.reference.count == 47)
        family.withLock { $0 = [701] }
        #expect(access.admit(t.reference, peer: 701) == nil, "not bound yet")
        access.bind(t.id, root: 700)
        #expect(access.admit(t.reference, peer: 701) == HostedAccess.Admission(id: t.id, label: "Antigravity", imagesShown: true))
        #expect(access.admit(t.reference, peer: 999) == nil, "not a descendant")
        #expect(access.admit(t.reference, peer: nil) == nil, "unknown peer")
        // Binding again cannot move it to another process.
        access.bind(t.id, root: 999)
        #expect(access.admit(t.reference, peer: 701) != nil)
        access.close(t.id)
        #expect(access.admit(t.reference, peer: 701) == nil)
        #expect(!access.hasOpen && !access.isOpen(t.id))
    }

    @Test func wrongOrMalformedReferencesAreRefused() throws {
        let access = HostedAccess(lineage: { _, _ in true })
        let t = try access.open(label: "Antigravity", imagesShown: false)
        access.bind(t.id, root: 700)
        var changed = Array(t.reference)
        changed[10] = changed[10] == "A" ? "B" : "A"
        for presented in [String(changed), "zyd_" + t.reference.dropFirst(4), "zyh_short", "", t.reference + "x"] {
            #expect(access.admit(presented, peer: 701) == nil, "\(presented.prefix(6))")
        }
        #expect(access.admit(t.reference, peer: 701)?.imagesShown == false)
        #expect(throws: AccessTokenError.invalidLabel) { try access.open(label: " \n ", imagesShown: true) }
    }

    @Test func theProcessTreeKnowsWhoDescendsFromWhom() async throws {
        let parents: [pid_t: pid_t] = [30: 20, 20: 10, 10: 1]
        #expect(ProcessTree.isDescendant(30, of: 10, parent: { parents[$0] }))
        #expect(ProcessTree.isDescendant(10, of: 10, parent: { parents[$0] }))
        #expect(!ProcessTree.isDescendant(10, of: 30, parent: { parents[$0] }))
        #expect(!ProcessTree.isDescendant(30, of: 1, parent: { parents[$0] }))
        // For real: a child this process starts descends from it.
        let child = try ChildProcess.spawn(.init(executable: "/bin/sleep", arguments: ["5"], environment: [:], directory: nil))
        #expect(ProcessTree.isDescendant(child.pid, of: getpid()))
        #expect(!ProcessTree.isDescendant(getpid(), of: child.pid))
        #expect(await child.stop(grace: 0.3).isEmpty)
    }
}

/// The MCP server admits a hosted run through its socket, whatever the
/// "Other AI tools" setting, and only for as long as the run lasts.
@Suite(.serialized) struct MCPHostedTests {
    @Test func aHostedRunConnectsWhileOtherAIToolsAreOffAndActsOnlyAfterTheUserAllows() async throws {
        let rig = MCPRig(hosted: HostedAccess(lineage: { _, _ in true }))
        try await withRig(rig) { rig in
            await rig.runner.attachStopSwitch()
            await rig.host.attach(rig.stopSwitch)
            await rig.showFinder()
            let ticket = try await rig.host.openHosted(label: "Antigravity", imagesShown: true)
            #expect(await rig.host.isListening)
            await rig.host.bindHosted(ticket.id, root: 4321)

            let client = try MiniClient(path: rig.socketPath)
            client.hello(token: ticket.reference)
            let look = try #require(await client.reply(client.call("zydive_look")))
            #expect(look.images.count == 1)
            #expect(rig.events.connected.map(\.origin) == [.agy])

            let act = client.call("zydive_act", ["lines": ["click 140 112"]])
            #expect(await realTimeUntil { rig.users.waitingCount == 1 })
            #expect(rig.input.calls.isEmpty)
            let request = try #require(await rig.answerConfirm(.allow))
            #expect(request.preview == "Antigravity: click 140 112")
            #expect(try #require(await client.reply(act)).text.contains("done (the user allowed it)"))
            #expect(rig.input.performedLines == ["click 140 112"])

            // An access token of another tool is still refused: the setting is off.
            let token = try await rig.tokens.issue(label: "Other").token
            let other = try MiniClient(path: rig.socketPath)
            other.hello(token: token)
            #expect(await other.reply(other.call("zydive_look"))?.errorCode == -32002)

            // Ending the run ends its connection and stops the socket.
            await rig.host.closeHosted(ticket.id)
            #expect(await realTimeUntil { client.ended })
            #expect(await rig.host.isListening == false)
        }
    }

    @Test func turningOtherAIToolsOffKeepsTheHostedRun() async throws {
        let rig = MCPRig(hosted: HostedAccess(lineage: { _, _ in true }))
        try await withRig(rig) { rig in
            let token = try await rig.start()
            await rig.showFinder()
            let ticket = try await rig.host.openHosted(label: "Antigravity", imagesShown: true)
            await rig.host.bindHosted(ticket.id, root: 4321)
            let hosted = try MiniClient(path: rig.socketPath)
            hosted.hello(token: ticket.reference)
            let external = try MiniClient(path: rig.socketPath)
            external.hello(token: token)
            #expect(await hosted.reply(hosted.call("zydive_look"))?.isError == false)
            #expect(await external.reply(external.call("zydive_look"))?.isError == false)

            try await rig.host.setEnabled(false)
            #expect(await realTimeUntil { external.ended })
            #expect(!hosted.ended)
            #expect(await rig.host.isListening)
            #expect(await hosted.reply(hosted.call("zydive_look"))?.isError == false)
            await rig.host.closeHosted(ticket.id)
            #expect(await rig.host.isListening == false)
        }
    }

    @Test func aReferenceFromAProcessOutsideTheRunIsRefused() async throws {
        // Real process lineage: this test process did not descend from pid 4321.
        let rig = MCPRig()
        try await withRig(rig) { rig in
            await rig.showFinder()
            let ticket = try await rig.host.openHosted(label: "Antigravity", imagesShown: true)
            let early = try MiniClient(path: rig.socketPath)
            early.hello(token: ticket.reference)
            #expect(await early.reply(early.call("zydive_look"))?.errorCode == -32002, "unbound: like nobody")
            await rig.host.bindHosted(ticket.id, root: 4321)
            let stranger = try MiniClient(path: rig.socketPath)
            stranger.hello(token: ticket.reference)
            #expect(await stranger.reply(stranger.call("zydive_look"))?.errorCode == -32002)
            #expect(rig.events.connected.isEmpty)
            await rig.host.closeHosted(ticket.id)
        }
    }

    @Test func textOnlyModeLeavesTheImageOut() async throws {
        let rig = MCPRig(hosted: HostedAccess(lineage: { _, _ in true }))
        try await withRig(rig) { rig in
            await rig.showFinder()
            let ticket = try await rig.host.openHosted(label: "Antigravity", imagesShown: false)
            await rig.host.bindHosted(ticket.id, root: 4321)
            let client = try MiniClient(path: rig.socketPath)
            client.hello(token: ticket.reference)
            let look = try #require(await client.reply(client.call("zydive_look", ["zoom": [0, 0, 100, 100]])))
            #expect(look.images.isEmpty)
            #expect(look.text.contains("#1 button \"Save\""))
            #expect(!look.text.contains("This image shows"))
            await rig.host.closeHosted(ticket.id)
        }
    }
}
