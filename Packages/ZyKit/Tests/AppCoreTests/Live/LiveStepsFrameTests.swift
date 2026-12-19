import Foundation
import TestSupport
import Testing

@testable import AppCore

/// After an `act` that ran steps the model gets one frame showing what they
/// did, before their result, so it need not ask `check`. Select all keeps
/// the focus in the field, so typing after it is still typing into it.
@Suite struct LiveStepsFrameTests {
    typealias F = TargetFixtures

    static let waiting = LiveToolbox.Options(
        resolver: TargetResolver.Options(wait: 0, tableWait: 0, grounderTimeout: 5), findWait: 0, settle: 0,
        checkWait: 5, checkTimeout: 5)

    @Test func theFrameAfterTheStepsGoesOutBeforeTheResult() async throws {
        let rig = LiveRig(options: Self.waiting)
        await rig.show(F.searchEnglish)
        let backend = FakeLiveBackend()
        let conversation = LiveConversation(backend: backend, toolbox: rig.toolbox)
        try await conversation.start()
        backend.emit(LiveConversationTests.act("call-1", ["click @\"Search button\""]))
        #expect(await realTimeUntil { rig.performed == ["press #3"] })
        // The screen reacts a moment later.
        rig.clock.advance(by: 0.5)
        let after = await rig.show(F.searchEnglish)
        // Then the screen stays still.
        #expect(
            await realTimeUntil {
                rig.clock.advance(by: 0.05)
                return backend.replies.count == 1
            })
        #expect(backend.sent == ["frame \(after.seq) \(LiveConversation.afterStepsNote)", "reply call-1"])
        await conversation.close()
    }

    @Test func onlyAnActThatRanStepsGetsAFrameAndOnlyOnce() async throws {
        let rig = LiveRig()
        await rig.show(F.searchEnglish)
        _ = await rig.toolbox.handle(
            ToolCall(id: "f", name: LiveTools.find, arguments: .object(["target": .string("Search button")])))
        #expect(await rig.toolbox.frameAfterSteps() == nil)
        _ = await rig.act(["click @\"Search button\""])
        rig.clock.advance(by: 0.5)
        let after = await rig.show(F.searchEnglish)
        #expect(await rig.toolbox.frameAfterSteps()?.seq == after.seq)
        #expect(await rig.toolbox.frameAfterSteps() == nil)
    }

    @Test func noFrameOlderThanTheSteps() async throws {
        let rig = LiveRig()
        await rig.show(F.searchEnglish)
        _ = await rig.act(["click @\"Search button\""])
        // Nothing new was captured after the click.
        #expect(await rig.toolbox.frameAfterSteps() == nil)
    }

    @Test func selectAllKeepsTheFocusOtherKeysMayMoveIt() {
        #expect(!Command.press(keys: ["cmd", "a"]).mayLeaveFocus)
        #expect(!Command.press(keys: ["rightcmd", "a"]).mayLeaveFocus)
        #expect(Command.press(keys: ["cmd", "shift", "a"]).mayLeaveFocus)
        #expect(Command.press(keys: ["a"]).mayLeaveFocus)
        #expect(Command.press(keys: ["return"]).mayLeaveFocus)
        #expect(Command.press(keys: ["tab"]).mayLeaveFocus)
        #expect(Command.press(keys: ["cmd", "v"]).mayLeaveFocus)
    }

    @Test func typingAfterSelectAllInTheFieldJustClickedIsNotJudged() async throws {
        let rig = LiveRig()
        await rig.show(F.searchEnglish)
        rig.focus(F.searchEnglish, 2)
        let result = await rig.act(["click @\"search field\"", "press cmd+a", "type \"Jev\""])
        #expect(result["ok"]?.bool == true)
        #expect(rig.performed.count == 3)
        #expect(rig.judge.state.withLock { $0.asked.map { "\($0)" } } == [])
    }

    @Test func theFocusCheckKnowsAFieldByItsPlaceholderOnly() {
        let field = UIElementInfo(
            id: 2, role: "AXSearchField", placeholder: "Search", identifier: "search-field",
            rect: PixelRect(x: 0, y: 0, width: 100, height: 20))
        // The focus reader reports one name, the placeholder here, as title.
        let read = RuleElement(role: "AXSearchField", title: "Search", identifier: "search-field")
        #expect(SafetyGate.sameElement(read, field))
        #expect(SafetyGate.sameElement(RuleElement(role: "AXSearchField", title: "Search"), field))
        // Another name, id or role: not it.
        #expect(!SafetyGate.sameElement(RuleElement(role: "AXSearchField", title: "Filter", identifier: "search-field"), field))
        #expect(!SafetyGate.sameElement(RuleElement(role: "AXSearchField", title: "Search", identifier: "chat-input"), field))
        #expect(!SafetyGate.sameElement(RuleElement(role: "AXTextField", title: "Search", identifier: "search-field"), field))
        // Nothing to go by: never the same.
        let bare = UIElementInfo(id: 3, role: "AXTextField", rect: PixelRect(x: 0, y: 0, width: 100, height: 20))
        #expect(!SafetyGate.sameElement(RuleElement(role: "AXTextField"), bare))
    }

    @Test func aClickInTheNextCallStillPicksTheButtonBesideTheField() async throws {
        let rig = LiveRig()
        let screen = TargetButtonListTests.screen(caption: nil)
        await rig.show(screen)
        rig.focus(screen, 10)
        _ = await rig.act(["click @\"Search\"", "type \"Jev\""])
        _ = await rig.act(["click @\"Search\""])
        #expect(rig.performed == ["press #10", "type \"Jev\"", "press #11"])
    }
}
