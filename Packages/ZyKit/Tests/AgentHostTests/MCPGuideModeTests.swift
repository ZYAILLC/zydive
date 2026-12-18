import AppCore
import Foundation
import TestSupport
import Testing

@testable import AgentHost

/// Another AI tool while the user chose guide mode: it is told so, its
/// actions are refused before any input, and its drawings reach the overlay
/// with their place.
@Suite(.serialized) struct MCPGuideModeTests {
    func connected(_ rig: MCPRig) async throws -> MiniClient {
        let token = try await rig.start()
        let client = try MiniClient(path: rig.socketPath)
        client.hello(token: token)
        return client
    }

    @Test func aToolInGuideModeIsToldItCannotActAndNothingActs() async throws {
        try await withRig(MCPRig(mode: .guide)) { rig in
            let client = try await connected(rig)
            await rig.showFinder()
            let look = try #require(await client.reply(client.call("zydive_look")))
            #expect(look.text.contains("Mode: guide."))
            #expect(look.text.contains("zydive_act lines are refused"))

            let reply = try #require(
                await client.reply(client.call("zydive_act", ["lines": ["click #1", "type \"hello\"", "press return"]])))
            #expect(reply.isError)
            #expect(reply.text.contains("1. click #1: refused: ZyDive is in guide mode: it never acts."))
            #expect(reply.text.contains("2. type: not run"))
            #expect(!reply.text.contains("hello"))
            #expect(rig.input.calls.isEmpty)
            #expect(rig.events.confirms.isEmpty, "nothing is offered to the user in guide mode")
        }
    }

    @Test func otherModesAreNotToldAboutGuideMode() async throws {
        try await withRig(MCPRig(mode: .background)) { rig in
            let client = try await connected(rig)
            await rig.showFinder()
            let look = try #require(await client.reply(client.call("zydive_look")))
            #expect(!look.text.contains("Mode: guide"))
        }
    }

    @Test func aToolsDrawingCarriesItsPlace() async throws {
        try await withRig(MCPRig(mode: .guide)) { rig in
            let client = try await connected(rig)
            await rig.showFinder()
            _ = await client.reply(client.call("zydive_look"))
            let reply = try #require(
                await client.reply(client.call("zydive_draw", ["lines": [#"box #2 "Send is here""#, "point 140 112"]])))
            #expect(!reply.isError)
            let draws = rig.events.all.compactMap { e -> DrawOp? in
                if case .engine(_, .draw(let d)) = e { d } else { nil }
            }
            #expect(draws.count == 2)
            #expect(draws.first?.place?.element == PixelRect(x: 300, y: 100, width: 80, height: 24))
            #expect(draws.first?.place?.pid == MCPRig.finder.pid)
            if case .draw(let d, _, let element, _)? = draws.first.map(OverlayMark.init) {
                #expect(d.shape == .box)
                #expect(element != nil)
            } else {
                Issue.record("the box has no place on the overlay")
            }
            if case .point? = draws.last.map(OverlayMark.init) {} else { Issue.record("the point has no place") }
            #expect(rig.input.calls.isEmpty)
        }
    }
}
