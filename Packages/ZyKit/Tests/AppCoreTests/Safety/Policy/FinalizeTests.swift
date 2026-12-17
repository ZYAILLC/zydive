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
        let nextTask = await gate.assess(Kit.line(#"open "https://docs.github.com/en""#), context: Kit.context(task: "read the docs"))
        #expect(nextTask.askReason == .unfamiliarURL)
    }
}
