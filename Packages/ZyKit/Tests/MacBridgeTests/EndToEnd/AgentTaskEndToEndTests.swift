import AppCore
import Foundation
import TestSupport
import Testing

@testable import MacBridge

/// Whole tasks in FixtureApp with a scripted model and the real Mac side
/// (see `AgentRig`), in background mode: FixtureApp stays behind whatever
/// app is in front, and nothing but FixtureApp is captured, read or driven.
///
/// Live: runs only with `ZY_LIVE_TESTS=1` (scripts/e2e.sh), with
/// Accessibility and Screen Recording for the process running the tests.
@Suite(.serialized, .liveExclusive) struct AgentTaskEndToEndTests {
    /// Search Jev, open the second result: typed through accessibility, the
    /// search runs, the second result opens, nothing asks.
    @Test(.enabled(if: AgentLive.ready("AgentTaskEndToEndTests.typeJevSearchAndOpenTheSecondResult")))
    func typeJevSearchAndOpenTheSecondResult() async throws {
        let model = ScriptedModel([
            { t in
                guard let field = t.n("search-field"), let button = t.n("search-button") else { return nil }
                return "type #\(field) \"Jev\"\npress #\(button)"
            },
            { t in t.n("result-2").map { "press #\($0)" } },
        ], finish: "done \"opened the second result\"")
        try await AgentRig.with("type-jev-and-search", RigOptions(section: "search"), model: model) { rig in
            let end = await rig.run("Search for Jev and open the second result")
            #expect(end?.reason == .unverified || end?.reason == .done, "\(String(describing: end))")
            let searched = rig.fixture.entries("search.submitted")
            #expect(searched.count == 1)
            #expect(searched.first?["query"]?.string == "Jev")
            let opened = rig.fixture.entries("search.opened")
            #expect(opened.count == 1)
            #expect(opened.first?["index"]?.int == 2)
            #expect(opened.first?["title"]?.string == "Jevgeni Kuznetsov")
            #expect(rig.island.asked.isEmpty, "nothing here needs asking")
            #expect(rig.fixtureInBackground, "background mode leaves the user's app in front")
            #expect(model.requests.allSatisfy { $0.frame?.frontApp?.pid == rig.fixture.pid }, "every round acts on FixtureApp")
        }
    }

    /// Message 张伟 from Design (there are two 张伟): the right contact is
    /// chosen, sending asks first, and only after "Allow" the message goes
    /// to that contact with that text. Declined: nothing is sent.
    @Test(
        .enabled(if: AgentLive.ready("AgentTaskEndToEndTests.messageZhangWeiOfDesignAsksFirst")),
        arguments: [true, false])
    func messageZhangWeiOfDesignAsksFirst(allow: Bool) async throws {
        let text = "周四三点可以"
        let model = ScriptedModel([
            { t in
                // The model picks the contact by name and department.
                guard let contact = t.named("张伟", "Design") else { return nil }
                return "press #\(contact.id)"
            },
            { t in t.n("chat-input").map { "type #\($0) \"\(text)\"\npress return" } },
        ], finish: "done \"sent\"")
        let island = IslandStandIn(allow ? .allow : .refuse)
        let name = allow ? "message-zhang-wei-allowed" : "message-zhang-wei-refused"
        try await AgentRig.with(name, RigOptions(section: "search"), model: model, island: island) { rig in
            let end = await rig.run("Message 张伟 from Design: \(text)")
            let chosen = rig.fixture.entries("chat.contactChosen")
            #expect(chosen.map { $0["id"]?.string } == ["contact-3"], "the 张伟 in Design, not the one in Sales")
            #expect(island.asked.count == 1, "sending asks first")
            #expect(island.asked.first?.kind == .send, "\(String(describing: island.asked.first))")
            let sent = rig.fixture.entries("chat.sent")
            if allow {
                #expect(sent.count == 1)
                #expect(sent.first?["id"]?.string == "contact-3")
                #expect(sent.first?["department"]?.string == "design")
                #expect(sent.first?["text"]?.string == text)
                #expect(end?.reason == .unverified || end?.reason == .done, "\(String(describing: end))")
            } else {
                #expect(sent.isEmpty, "declined: nothing is sent")
                #expect(end?.reason == .declined, "\(String(describing: end))")
            }
            #expect(rig.fixtureInBackground)
        }
    }
}
