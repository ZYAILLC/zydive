import Foundation
import Testing

@testable import AppCore

/// One test per row of the command table: where a line goes once steps 1
/// to 4 let it through. "Step 7" is proven by the judge being asked.
@Suite struct CommandTableTests {
    // Row: move scroll wait inspect say note task plan ask done copy, drawing -> allowed.
    @Test(arguments: [
        "move 10 20", "scroll 100 200 0 120", "wait 500", "inspect 0 0 100 100", #"say "Opening Mail""#,
        #"note "the draft is saved""#, #"task add "check the inbox""#, #"plan "open Mail" "reply""#,
        #"ask "Which account?" "Work" "Home""#, #"done "replied""#, "copy 0 0 100 100", #"point 10 20 "here""#,
        "clear",
    ])
    func harmlessLinesRunWithoutTheJudge(_ text: String) async {
        let judge = ScriptedJudge(.score(0.99, .send))
        let v = await Kit.gate(judge).assess(Kit.line(text), context: Kit.context())
        #expect(v.allowed, "\(text)")
        #expect(v.step == .commandTable)
        #expect(judge.calls == 0)
    }

    // Row: press with keys in SAFE_KEYS or SAFE_COMBOS -> allowed.
    @Test(arguments: ["press tab", "press down", "press escape", "press pagedown", "press cmd+l", "press cmd+t", "press shift+tab"])
    func safeKeysRun(_ text: String) async {
        let judge = ScriptedJudge(.score(0.99, .other))
        let v = await Kit.gate(judge).assess(Kit.line(text), context: Kit.context())
        #expect(v.allowed && v.step == .commandTable, "\(text)")
        #expect(judge.calls == 0)
    }

    // Row: press of other keys (a lone delete) and hold of a non-modifier -> step 7.
    @Test(arguments: ["press delete", "press a", "press cmd+s", "hold a"])
    func otherKeysAskTheJudge(_ text: String) async {
        let judge = ScriptedJudge(.score(0.1, .other))
        let v = await Kit.gate(judge).assess(Kit.line(text), context: Kit.context())
        #expect(v.step == .judge, "\(text)")
        #expect(judge.calls == 1)
    }

    // Row: hold a modifier -> allowed; later keys are checked as the combination.
    @Test func holdingAModifierRunsAndLaterKeysCountAsTheCombination() async {
        let judge = ScriptedJudge(.score(0.1, .other))
        let gate = Kit.gate(judge)
        let hold = await gate.assess(Kit.line("hold cmd"), context: Kit.context())
        #expect(hold.allowed && hold.step == .commandTable)
        // A safe navigation key under a held Cmd is no longer a safe key.
        let down = await gate.assess(Kit.line("press down"), context: Kit.context(planned: ["cmd"]))
        #expect(down.step == .judge)
        // Delete under a held Cmd is Move to Trash.
        let delete = await gate.assess(Kit.line("press delete"), context: Kit.context(planned: ["cmd"]))
        #expect(delete.askReason == .riskyKeyCombo && delete.kind == .delete)
        #expect(judge.calls == 1)
    }

    // Row: hold mouse, release mouse, drag -> step 7.
    @Test(arguments: ["hold mouse", "release mouse", "drag 10 20 300 400"])
    func mouseButtonsAskTheJudge(_ text: String) async {
        let judge = ScriptedJudge(.score(0.1, .other))
        let v = await Kit.gate(judge).assess(Kit.line(text), context: Kit.context())
        #expect(v.step == .judge && v.allowed, "\(text)")
        #expect(judge.calls == 1)
    }

    // Row (same): drawing on a painting canvas asks the judge once per round.
    @Test func canvasStrokesAskTheJudgeOncePerRound() async {
        let judge = ScriptedJudge(.score(0.1, .other))
        let gate = Kit.gate(judge)
        for text in ["drag 10 20 30 40", "drag 30 40 50 60", "hold mouse", "release mouse"] {
            let v = await gate.assess(Kit.line(text), context: Kit.context(round: 3, canvas: true))
            #expect(v.allowed)
        }
        #expect(judge.calls == 1)
        _ = await gate.assess(Kit.line("drag 1 2 3 4"), context: Kit.context(round: 4, canvas: true))
        #expect(judge.calls == 2)
        // Off the canvas every stroke is judged.
        _ = await gate.assess(Kit.line("drag 1 2 3 4"), context: Kit.context(round: 4, canvas: false))
        #expect(judge.calls == 3)
    }

    // Row: press #N, focus #N -> step 5 or 6 when their conditions hold, else step 7.
    @Test func elementPressAndFocusUseTheFastLaneOrAClearTarget() async {
        let judge = ScriptedJudge(.score(0.1, .other))
        let gate = Kit.gate(judge)
        let fast = await gate.assess(Kit.line("press #1"), context: Kit.context())
        #expect(fast.step == .fastLane && fast.axOnly)
        let clear = await gate.assess(Kit.line("press #2"), context: Kit.context(webArea: [2: false]))
        #expect(clear.step == .clearTarget && clear.allowed && !clear.axOnly)
        let focus = await gate.assess(Kit.line("focus #2"), context: Kit.context(webArea: [2: false]))
        #expect(focus.step == .clearTarget)
        #expect(judge.calls == 0)
        // Unnamed: neither condition holds.
        let unnamed = await gate.assess(Kit.line("press #5"), context: Kit.context(webArea: [5: false]))
        #expect(unnamed.step == .judge)
        let focusUnnamed = await gate.assess(Kit.line("focus #5"), context: Kit.context(webArea: [5: false]))
        #expect(focusUnnamed.step == .judge)
        #expect(judge.calls == 2)
    }

    // Row: type #N -> step 5 when its conditions hold, else step 7.
    @Test func elementTypeUsesTheFastLaneElseTheJudge() async {
        let judge = ScriptedJudge(.score(0.1, .other))
        let gate = Kit.gate(judge)
        let fast = await gate.assess(Kit.line(#"type #1 "weather tomorrow""#), context: Kit.context())
        #expect(fast.step == .fastLane && fast.axOnly && fast.allowed)
        // A sensitive field name is never on the fast lane, and step 6 does not apply to typing.
        let card = await gate.assess(Kit.line(#"type #7 "hello""#), context: Kit.context(webArea: [7: false]))
        #expect(card.step == .judge)
        #expect(judge.calls == 1)
    }

    // Row: type without #N -> step 7, unless this round's focus #N set the focus.
    @Test func typeWithoutElementIsJudgedUnlessFocusWasJustSet() async {
        let judge = ScriptedJudge(.score(0.1, .other))
        let gate = Kit.gate(judge)
        let field = Kit.focus("AXTextField", title: "Search")
        let plain = await gate.assess(Kit.line(#"type "weather""#), context: Kit.context(focus: field))
        #expect(plain.step == .judge)
        let afterFocus = await gate.assess(Kit.line(#"type "weather""#), context: Kit.context(focus: field, focusSet: 1))
        #expect(afterFocus.step == .fastLane && afterFocus.axOnly)
        // Focus set on a field the fast lane does not take: still judged.
        let sensitive = await gate.assess(Kit.line(#"type "4242""#), context: Kit.context(focusSet: 7))
        #expect(sensitive.step == .judge)
        #expect(judge.calls == 2)
    }

    // Row: click, double at a point -> step 6 when its conditions hold, else step 7.
    @Test func pointClicksUseAClearTargetElseTheJudge() async {
        let judge = ScriptedJudge(.score(0.1, .other))
        let gate = Kit.gate(judge)
        let archive = Kit.hit(100, 200, role: "AXButton", title: "Archive")
        let click = await gate.assess(Kit.line("click 100 200"), context: Kit.context(pointHit: archive))
        #expect(click.step == .clearTarget && click.allowed)
        let double = await gate.assess(Kit.line("double 100 200"), context: Kit.context(pointHit: archive))
        #expect(double.step == .clearTarget)
        #expect(judge.calls == 0)
        // Nothing read again at the point: judged.
        let blind = await gate.assess(Kit.line("click 100 200"), context: Kit.context())
        #expect(blind.step == .judge)
        #expect(judge.calls == 1)
    }

    // Row: open an app or a folder -> allowed.
    @Test(arguments: [#"open "Safari""#, #"open "Downloads""#, #"open "~/Documents""#])
    func openingAppsAndFoldersRuns(_ text: String) async {
        let judge = ScriptedJudge(.score(0.99, .other))
        let v = await Kit.gate(judge).assess(Kit.line(text), context: Kit.context())
        #expect(v.allowed && v.step == .commandTable, "\(text)")
        #expect(judge.calls == 0)
    }

    // Row: open a link -> allowed once it passes the new-site check; a
    // site the user did not name goes to the judge, and without a judge the
    // user is asked.
    @Test func openingALinkRunsOnlyAfterTheSiteCheck() async {
        let judge = ScriptedJudge(.score(0.99, .other))
        let gate = Kit.gate(judge)
        let named = await gate.assess(
            Kit.line(#"open "https://github.com/apple""#), context: Kit.context(task: "open github.com/apple"))
        #expect(named.allowed && named.step == .commandTable)
        #expect(judge.calls == 0)
        let unnamed = await gate.assess(Kit.line(#"open "https://evil-site.com/x""#), context: Kit.context(task: "read my mail"))
        #expect(unnamed.askReason == .unfamiliarURL && unnamed.step == .judge)
        #expect(unnamed.host == "evil-site.com" && unnamed.url == "https://evil-site.com/x")
        #expect(judge.calls == 1)
        let alone = await Kit.gate(nil).assess(
            Kit.line(#"open "https://evil-site.com/x""#), context: Kit.context(task: "read my mail"))
        #expect(alone.askReason == .unfamiliarURL && alone.step == .name)
    }

    // The default: anything not in the table goes to step 7.
    @Test func unregisteredCommandsFallToTheJudge() async {
        #expect(CommandRoute.route(verb: "swipe", command: nil) == .judge)
        #expect(CommandRoute.route(verb: "release", command: .release(key: "cmd")) == .judge)
        let judge = ScriptedJudge(.score(0.1, .other))
        let gate = Kit.gate(judge)
        // `release KEY` and `release all` are not in the table.
        let release = await gate.assess(Kit.line("release cmd"), context: Kit.context())
        #expect(release.step == .judge)
        let all = await gate.assess(Kit.line("release all"), context: Kit.context())
        #expect(all.step == .judge)
        #expect(judge.calls == 2)
        // Every verb the table lists is one the parser produces: no stale rows.
        let verbs = Set(
            [
                "move 1 1", "scroll 1 1 0 1", "wait 1", "inspect 0 0 9 9", #"say "a""#, #"note "a""#, #"task add "a""#,
                #"plan "a""#, #"ask "Which?""#, #"done "a""#, "copy 0 0 9 9", "press tab", "hold cmd", "drag 1 1 2 2",
                "press #1", "focus #1", #"type #1 "a""#, #"type "a""#, "click 1 1", "double 1 1", #"open "Safari""#,
            ].map { Kit.line($0).command.wire.verb })
        #expect(Set(CommandRoute.table.keys) == verbs)
    }
}
