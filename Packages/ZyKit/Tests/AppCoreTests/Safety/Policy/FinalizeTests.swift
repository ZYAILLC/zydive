import Foundation
import Testing

@testable import AppCore

/// The check in command order: lines are assessed ahead of time, and
/// checked again just before they run against what earlier lines did.
@Suite struct FinalizeTests {
    /// Assesses, finalizes and (unless refused) records a line, as the runner does.
    @discardableResult
    static func run(_ gate: SafetyGate, _ text: String, _ ctx: PolicyContext) async -> GateVerdict {
        let line = Kit.line(text)
        let v = await gate.assess(line, context: ctx)
        let f = await gate.finalize(v, line: line, context: ctx)
        if f.denyReason == nil { await gate.noteRan(line, context: ctx) }
        return f
    }

    /// Assessed while the model wrote, before a password field had the
    /// focus: the check just before typing asks about the password field
    /// instead, so the confirmation hides the text and "Ask me first" off
    /// does not let it through.
    @Test func secureInputSeenOnlyAtRunTimeTurnsTheQuestionIntoAPasswordOne() async {
        for askMeFirst in [true, false] {
            let gate = Kit.gate(ScriptedJudge(.score(0.9, .send)), askMeFirst: askMeFirst)
            let line = Kit.line(#"type "hunter2""#)
            let focus = Kit.focus("AXTextField", title: "Message")
            let early = await gate.assess(line, context: Kit.context(focus: focus))
            #expect(early.askReason == .judged(.send) || early.allowed)
            let f = await gate.finalize(early, line: line, context: Kit.context(focus: focus, secureInput: true))
            #expect(f.askReason == .secureField, "askMeFirst \(askMeFirst)")
            #expect(f.secure && f.kind == .credential)
        }
    }

    /// Pasting or pressing a character key into a password field puts a
    /// secret there just like typing: it asks, also with "Ask me first" off.
    @Test func pastingIntoAPasswordFieldAsksLikeTyping() async {
        for askMeFirst in [true, false] {
            let gate = Kit.gate(ScriptedJudge(.score(0.1, .other)), askMeFirst: askMeFirst)
            let secure = Kit.focus("AXSecureTextField", title: "Password")
            for keys in ["press cmd+v", "press control+v", "press a", "press shift+7"] {
                let v = await Self.run(gate, keys, Kit.context(focus: secure))
                #expect(v.askReason == .secureField && v.secure, "\(keys) askMeFirst \(askMeFirst)")
            }
            let viaSecureInput = await Self.run(gate, "press cmd+v", Kit.context(focus: nil, secureInput: true))
            #expect(viaSecureInput.askReason == .secureField)
            // Moving around the field or leaving it is not entering text.
            for keys in ["press tab", "press left", "press cmd+a", "press escape"] {
                let v = await Self.run(gate, keys, Kit.context(focus: secure))
                #expect(v.askReason != .secureField, "\(keys)")
            }
            // Anywhere else, paste is not a password question.
            let plain = await Self.run(gate, "press cmd+v", Kit.context(focus: Kit.focus("AXTextField", title: "Name")))
            #expect(plain.askReason != .secureField)
        }
    }

    @Test func aHeldKeyChangesWhatALaterPressMeans() async {
        let judge = ScriptedJudge(.score(0.1, .other))
        let gate = Kit.gate(judge)
        let ctx = Kit.context()
        // Both assessed before either ran: `press delete` looked harmless.
        let hold = Kit.line("hold cmd")
        let press = Kit.line("press delete", index: 1)
        let vHold = await gate.assess(hold, context: ctx)
        let vPress = await gate.assess(press, context: ctx)
        #expect(vHold.allowed && vPress.allowed)
        // In command order: cmd is down when delete goes down.
        _ = await gate.finalize(vHold, line: hold, context: ctx)
        await gate.noteRan(hold, context: ctx)
        let f = await gate.finalize(vPress, line: press, context: ctx)
        #expect(f.askReason == .riskyKeyCombo && f.kind == .delete)
        #expect(f.step == .inOrder)
    }

    @Test func heldKeysTurnIntoASystemCombination() async {
        let gate = Kit.gate()
        let ctx = Kit.context()
        let q = Kit.line("press q", index: 2)
        let vq = await gate.assess(q, context: ctx)
        #expect(vq.denyReason == nil)
        await FinalizeTests.run(gate, "hold control", ctx)
        await FinalizeTests.run(gate, "hold cmd", ctx)
        let f = await gate.finalize(vq, line: q, context: ctx)
        #expect(f.denyReason == .systemKeyCombo)
    }

    @Test func aFastLaneLineWithAKeyHeldIsAssessedAgain() async {
        let judge = ScriptedJudge(.score(0.9, .send))
        let gate = Kit.gate(judge)
        let ctx = Kit.context()
        let type = Kit.line(#"type #1 "hello""#)
        let v = await gate.assess(type, context: ctx)
        #expect(v.step == .fastLane)
        await FinalizeTests.run(gate, "hold option", ctx)
        let f = await gate.finalize(v, line: type, context: ctx)
        #expect(f.step == .inOrder && f.asks && !f.axOnly)
    }

    @Test func aLineAssessedWithoutTheFastLaneStaysOffItWhenAssessedAgain() async {
        let judge = ScriptedJudge(.score(0.1, .other))
        let gate = Kit.gate(judge)
        let type = Kit.line(#"type #1 "hello""#)
        // Accessibility could not set the focus: assessed again without the fast lane,
        // while an earlier line of the round was going to hold Shift.
        let v = await gate.assess(type, context: Kit.context(planned: ["shift"]), allowFast: false)
        #expect(v.step == .judge)
        // Shift was never held: the keys differ, so it is assessed again.
        let f = await gate.finalize(v, line: type, context: Kit.context())
        #expect(f.step != .fastLane && !f.axOnly)
        #expect(judge.calls == 2)
    }

    @Test func aTerminalCommandTypedInPiecesIsCheckedWholeAtReturn() async {
        let gate = Kit.gate(ScriptedJudge(.score(0.1, .other)))
        let shell = Kit.context(app: Kit.terminal, focus: Kit.focus("AXTextArea", title: "shell"))
        for piece in [#"type "rm -r""#, #"type "f ""#, #"type "~/""#] {
            let v = await FinalizeTests.run(gate, piece, shell)
            #expect(v.denyReason == nil, "\(piece)")
        }
        let enter = await FinalizeTests.run(gate, "press return", shell)
        #expect(enter.denyReason == .dangerousTerminalText && enter.step == .inOrder)
    }

    @Test func anAgentStartedInPiecesIsRefusedAtReturn() async {
        let gate = Kit.gate(ScriptedJudge(.score(0.1, .other)))
        let shell = Kit.context(app: Kit.terminal, focus: Kit.focus("AXTextArea", title: "shell"))
        await FinalizeTests.run(gate, #"type "codex ""#, shell)
        await FinalizeTests.run(gate, #"type "--yo""#, shell)
        await FinalizeTests.run(gate, #"type "lo""#, shell)
        let enter = await FinalizeTests.run(gate, "press return", shell)
        #expect(enter.denyReason == .unsafeAgentLaunch)
    }

    @Test func aHarmlessTypedLineRunsAtReturn() async {
        let gate = Kit.gate(ScriptedJudge(.score(0.1, .other)))
        let shell = Kit.context(app: Kit.terminal, focus: Kit.focus("AXTextArea", title: "shell"))
        await FinalizeTests.run(gate, #"type "ls ""#, shell)
        await FinalizeTests.run(gate, #"type "-la""#, shell)
        // Return in a terminal view may run anything: it asks, but is not refused.
        let enter = await FinalizeTests.run(gate, "press return", shell)
        #expect(enter.denyReason == nil)
    }

    @Test func focusMovingToAChatBoxBeforeReturnAsks() async {
        let gate = Kit.gate(ScriptedJudge(.score(0.1, .other)))
        let enter = Kit.line("press return")
        let planned = await gate.assess(enter, context: Kit.context(focus: Kit.focus("AXSearchField", title: "Search")))
        #expect(planned.allowed)
        let now = Kit.context(focus: Kit.focus("AXTextArea", title: "Message"))
        let f = await gate.finalize(planned, line: enter, context: now)
        #expect(f.askReason == .returnMaySend && f.step == .inOrder)
    }

    /// A table whose #1 is a search field, where Return never sends.
    static let searchTable = ElementTable(
        id: Kit.tableID, frameSeq: 1, items: [1: Kit.el(1, "AXSearchField", title: "Search")], truncated: false)

    /// `focus #1` focused the search field earlier in the round (`focusSet`);
    /// `focus` is the focus read now.
    static func afterFocusOne(_ focus: FocusInfo?) -> PolicyContext {
        var c = Kit.context(focus: focus, focusSet: 1)
        c.table = searchTable
        return c
    }

    /// `focus #1` (a search field), then a click into the message body, then
    /// Return: the Return goes to the message body, so it may send. The
    /// round's focused element no longer stands for the focus.
    @Test func returnAfterAClickMovedTheFocusOnAsksAgainstTheLiveFocus() async {
        let judge = ScriptedJudge(.score(0.1, .other))
        let gate = Kit.gate(judge)
        let search = Kit.focus("AXSearchField", title: "Search")
        let body = Kit.focus("AXTextArea", title: "Message body")
        let enter = Kit.line("press return", table: Self.searchTable)
        // Assessed while the focus still sat in the search field: harmless.
        let early = await gate.assess(enter, context: Self.afterFocusOne(search))
        #expect(early.allowed)
        // As it runs, the focus is in the message body.
        let f = await gate.finalize(early, line: enter, context: Self.afterFocusOne(body))
        #expect(f.askReason == .returnMaySend && f.kind == .send && f.step == .inOrder)
        #expect(f.targetName == "Message body")
        // Assessed afresh with the focus moved: the same, without the judge.
        let fresh = await gate.assess(enter, context: Self.afterFocusOne(body))
        #expect(fresh.askReason == .returnMaySend && fresh.targetName == "Message body")
    }

    /// The focus could not be read when Return runs: unknown focus asks,
    /// even though `focus #1` set it earlier in the round.
    @Test func returnWithTheFocusUnknownAsksEvenAfterFocusSet() async {
        let gate = Kit.gate(ScriptedJudge(.score(0.1, .other)))
        let enter = Kit.line("press return", table: Self.searchTable)
        let v = await gate.assess(enter, context: Self.afterFocusOne(nil))
        #expect(v.askReason == .unknownFocus)
        let space = await gate.assess(Kit.line("press space", table: Self.searchTable), context: Self.afterFocusOne(nil))
        #expect(space.askReason == .unknownFocus)
    }

    /// Typing after the focus moved is no `type #1`: no fast lane, and the
    /// judge is told about the element that has the focus now.
    @Test func typingAfterTheFocusMovedOnIsJudgedOnTheLiveFocus() async {
        let judge = ScriptedJudge(.score(0.1, .other))
        let gate = Kit.gate(judge)
        let body = Kit.focus("AXTextArea", title: "Message body")
        let type = Kit.line(#"type "hello""#, table: Self.searchTable)
        let v = await gate.assess(type, context: Self.afterFocusOne(body))
        #expect(v.step == .judge && !v.axOnly)
        #expect(judge.asked.count == 1)
        #expect(judge.asked.first?.contains("Message body") == true, "\(judge.asked)")
        #expect(judge.asked.first?.contains("Search") == false)
        // Still on the search field: the round's element stands for it.
        let still = await gate.assess(type, context: Self.afterFocusOne(Kit.focus("AXSearchField", title: "Search")))
        #expect(still.step == .fastLane && still.axOnly)
    }

    @Test func finalizeNeverLoosensARefusal() async {
        let gate = Kit.gate()
        let line = Kit.line("press cmd+option+escape")
        let v = await gate.assess(line, context: Kit.context())
        let f = await gate.finalize(v, line: line, context: Kit.context())
        #expect(f.denyReason == .systemKeyCombo)
    }

    @Test func sitesOpenedInTheTaskAreKnownAfterwards() async {
        let gate = Kit.gate(ScriptedJudge(.score(0.1, .other)))
        let ctx = Kit.context(task: "open github.com")
        await FinalizeTests.run(gate, #"open "https://github.com""#, ctx)
        #expect(await gate.visitedSites == ["github.com"])
        let later = await gate.assess(Kit.line(#"open "https://docs.github.com/en""#), context: Kit.context(task: "read the docs"))
        #expect(later.allowed)
        await gate.beginTask()
        // A new task: the site is new again, so the judge is asked about it.
        let nextTask = await gate.assess(Kit.line(#"open "https://docs.github.com/en""#), context: Kit.context(task: "read the docs"))
        #expect(nextTask.allowed && nextTask.step == .judge)
    }
}
