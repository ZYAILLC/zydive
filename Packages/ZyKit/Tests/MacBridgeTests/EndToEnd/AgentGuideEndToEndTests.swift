import AppCore
import Foundation
import TestSupport
import Testing

@testable import MacBridge

/// Guide mode in FixtureApp with a scripted model and the real Mac side
/// (see `AgentRig`): the model shows one step at a time, the test does each
/// step as the user would (through accessibility, on FixtureApp only), and
/// the next step comes when the screen changes. Nothing is sent to any
/// model, and the agent never acts.
///
/// Live: runs only with `ZY_LIVE_TESTS=1` (scripts/e2e.sh), with
/// Accessibility and Screen Recording for the process running the tests.
@Suite(.serialized, .liveExclusive) struct AgentGuideEndToEndTests {
    @Test(.enabled(if: AgentLive.ready("AgentGuideEndToEndTests.theGuideFollowsTheUserAndNeverActs")))
    func theGuideFollowsTheUserAndNeverActs() async throws {
        let model = ScriptedModel([
            { t in
                guard let field = t.n("search-field") else { return nil }
                // The acting lines are there to be refused.
                return #"plan "Type Jev in the search field" "Press Search""# + "\n"
                    + "step 1 #\(field) \"Type Jev here\" keep\n" + "click 10 10\n" + "press #\(field)"
            },
            { t in t.n("search-button").map { "task done 1\nstep 2 #\($0) \"Press Search\" keep" } },
        ], finish: "task done 2\ndone \"You searched for Jev.\"")
        try await AgentRig.with("guide-search", RigOptions(section: "search", mode: .guide), model: model) { rig in
            #expect(await rig.engine.start(TaskRequest("how do I search for Jev", mode: .guide)))
            #expect(await Self.within(15) { await rig.engine.guideWaiting })
            #expect(model.requests.count == 1)
            #expect(rig.fixture.entries("search.submitted").isEmpty)

            // The user types into the field the guide marked.
            _ = try await rig.ax.setValue("search-field", "Jev")
            #expect(await Self.within(15) { model.requests.count == 2 })
            #expect(model.requests.dropFirst().first?.context.contains("the app's controls or values changed") == true)
            #expect(await Self.within(15) { await rig.engine.guideWaiting })

            // The user presses Search.
            _ = try await rig.ax.press("search-button")
            #expect(await Self.within(15) { await rig.engine.lastEnd != nil })
            let end = await rig.engine.lastEnd
            #expect(end?.reason == .answered, "\(String(describing: end))")
            #expect(end?.actions == 0)
            #expect(await rig.runner.sentCount == 0, "guide mode sends no input")
            // Only the user's own press searched.
            #expect(rig.fixture.entries("search.submitted").count == 1)
            #expect(rig.fixtureInBackground, "guide mode never brings an app forward")
            // The marks went out on the elements they name.
            let draws = rig.record.all.compactMap { if case .draw(let d) = $0 { d } else { nil } }
            #expect(draws.contains { $0.line.hasPrefix("step 1 #") && $0.place?.element != nil })
        }
    }

    static func within(_ seconds: Double, _ condition: () async -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return await condition()
    }
}
