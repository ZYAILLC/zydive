import AppCore
import Foundation
import Synchronization
import TestSupport
import Testing

@testable import AgentHost
@testable import MacBridge

/// The safety scenarios for other AI tools on FixtureApp, with the real
/// element reader, target probe and Mac input: what a tool sends goes
/// through the same computer bridge, safety gate and command runner as in
/// the app. A stand-in answers the island. Only the FixtureApp process the
/// rig starts is captured, read or driven; nothing goes to any model.
///
/// Live: runs only with ZY_LIVE_TESTS=1 (scripts/e2e.sh) and the
/// permissions; otherwise every test prints SKIPPED. The same scenarios
/// run with fakes in `ExternalToolSafetyScenarioTests`.
@Suite(.serialized) struct ExternalToolSafetyEndToEndTests {
    static func bridge(_ rig: AgentRig) -> ComputerBridge {
        let wiring = AgentWiring(
            clock: rig.clock, screen: rig.pump, frames: rig.frames, elements: rig.feed, probe: rig.probe, gate: rig.gate,
            runner: rig.runner, userGate: rig.island, stopSwitch: nil)
        return ComputerBridge(
            wiring: wiring, options: .init(frameWait: 3, maxFrameAge: 2, tableWait: 3, settle: 0.5), mode: { .background })
    }

    static func tool(_ name: String) -> MCPClient {
        MCPClient(connection: UUID(), tokenID: "live-\(name)", label: name, origin: .externalTool(name: name))
    }

    /// A look whose element table lists `identifier`, from a picture taken
    /// after `after` (clock seconds) when given.
    static func look(_ bridge: ComputerBridge, listing identifier: String, after: Double? = nil) async -> (
        ComputerBridge.Look, Int
    )? {
        for _ in 0..<20 {
            let look = await bridge.look()
            let fresh = after.map { t in (look.frame?.capturedAt ?? 0) > t } ?? true
            if fresh, let n = look.table?.items.values.first(where: { $0.identifier == identifier })?.id { return (look, n) }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return nil
    }

    /// "Ask me first" off: a tool picks a contact, types in the chat and
    /// presses Return. Every line asks; Return asks as sending and, declined,
    /// nothing is sent.
    @Test(.enabled(if: AgentLive.ready("ExternalToolSafetyEndToEndTests.aToolSendingInTheChatStillAsksWithAskMeFirstOff")))
    func aToolSendingInTheChatStillAsksWithAskMeFirstOff() async throws {
        let island = IslandStandIn(deciding: { $0.kind == .send ? .refuse : .allow })
        let options = RigOptions(section: "search", safety: SafetySettings(askMeFirst: false))
        try await AgentRig.with("tool-chat-asks", options, model: ScriptedModel([]), island: island) { rig in
            let bridge = Self.bridge(rig)
            let tool = Self.tool("Live Tool")
            let (look, contact) = try #require(await Self.look(bridge, listing: "contact-2"))
            _ = try await bridge.act(["press #\(contact)"], on: look, client: tool)
            // Choosing a contact rebuilds the chat window: its old text field
            // is gone, so the tool looks again at a picture taken after that.
            let pressed = rig.clock.now()
            _ = try await rig.fixture.waitFor("chat.contactChosen")
            let (chat, field) = try #require(await Self.look(bridge, listing: "chat-input", after: pressed))
            let out = try await bridge.act(["type #\(field) \"See you then\"", "press return"], on: chat, client: tool)
            #expect(island.asked.count == 3, "every line of the tool asked: \(island.asked.map(\.kind))")
            #expect(island.asked.last?.kind == .send, "Return in the chat asks as sending")
            #expect(out.last?.code == .refused)
            #expect(rig.fixture.entries("chat.sent").isEmpty, "declined: nothing is sent")
        }
    }

    /// While the user has not answered a tool's line, another tool pressing
    /// the island's Allow shortcut only waits behind it, and its own line
    /// asks too: nothing reaches FixtureApp without the user.
    @Test(.enabled(if: AgentLive.ready("ExternalToolSafetyEndToEndTests.anotherToolCannotAnswerForTheUser")))
    func anotherToolCannotAnswerForTheUser() async throws {
        let island = IslandStandIn(.hold, .refuse)
        try await AgentRig.with("tool-cannot-confirm", RigOptions(section: "search"), model: ScriptedModel([]), island: island) {
            rig in
            #expect(try await rig.ax.press("contact-2") == .success)
            _ = try await rig.fixture.waitFor("chat.contactChosen")
            let bridge = Self.bridge(rig)
            let (look, field) = try #require(await Self.look(bridge, listing: "chat-input"))
            let first = Task { try await bridge.act(["type #\(field) \"See you then\""], on: look, client: Self.tool("Tool A")) }
            #expect(await realTimeUntil(seconds: 10) { island.isHolding })
            let second = Task { try await bridge.act(["press cmd+return", "press return"], on: look, client: Self.tool("Tool B")) }
            try await Task.sleep(for: .seconds(1))
            #expect(island.isHolding, "still waiting for the user")
            #expect(island.asked.count == 1, "the second tool's lines wait their turn")
            #expect(rig.fixture.entries("chat.sent").isEmpty)
            island.answer(.refuse)
            _ = try await first.value
            let out = try await second.value
            #expect(out.first?.code == .refused, "its own line asked the user, who declined")
            #expect(rig.fixture.entries("chat.sent").isEmpty, "nothing was sent")
        }
    }
}
