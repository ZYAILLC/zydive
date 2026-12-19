import Foundation
import Testing

@testable import AppCore

/// "Let the judge decide": a rule's question goes to the judge first.
@Suite struct JudgeDecidesTests {
    static let message = Kit.focus("AXTextArea", title: "Message")

    static func gate(_ judge: ScriptedJudge?) -> SafetyGate { Kit.gate(judge, judgeDecides: true) }

    // MARK: what no longer asks

    @Test func aRulesQuestionTheJudgeFindsHarmlessRuns() async {
        let judge = ScriptedJudge(.score(0.1, .other))
        let gate = Self.gate(judge)
        let cases: [(String, PolicyContext, AskReason)] = [
            ("press return", Kit.context(app: Kit.mail, focus: Self.message), .returnMaySend),
            ("press return", Kit.context(focus: nil), .unknownFocus),
            ("press #3", Kit.context(), .riskyName(.send)),
            ("press cmd+w", Kit.context(), .riskyKeyCombo),
            ("type \"a\\nb\"", Kit.context(focus: Kit.focus("AXTextArea", title: "Body")), .multilineText),
        ]
        for (text, ctx, reason) in cases {
            // Without the setting the rule asks.
            let plain = await Kit.gate(ScriptedJudge(.score(0.1, .other))).assess(Kit.line(text), context: ctx)
            #expect(plain.askReason == reason, "\(text)")
            let v = await gate.assess(Kit.line(text), context: ctx)
            #expect(v.allowed && v.step == .judgeCleared, "\(text)")
            #expect(v.assessment.source.hasPrefix("judge_decides:"), "\(text)")
        }
        #expect(judge.calls == cases.count)
    }

    @Test func theJudgeIsToldWhatTheRuleFound() async {
        let judge = ScriptedJudge(.score(0.1, .other))
        _ = await Self.gate(judge).assess(
            Kit.line("press return"), context: Kit.context(app: Kit.mail, focus: Self.message))
        let asked = judge.asked.first ?? ""
        #expect(asked.hasPrefix("press return"))
        #expect(asked.contains(#"in app "Mail""#))
        #expect(asked.hasSuffix("a fixed rule flagged it: Return in this field may send a message"))
    }

    @Test func aLiveConversationIsTreatedTheSame() async {
        let v = await Self.gate(ScriptedJudge(.score(0.1, .other))).assess(
            Kit.line("press return"), context: Kit.context(origin: .liveModel, focus: nil))
        #expect(v.allowed && v.step == .judgeCleared)
    }

    // MARK: what still asks

    @Test func whatTheJudgeFindsRiskyStillAsksAndItIsAskedOnce() async {
        let judge = ScriptedJudge(.score(0.9, .send))
        let gate = Self.gate(judge)
        let line = Kit.line("press return")
        let ctx = Kit.context(app: Kit.mail, focus: Self.message)
        let v = await gate.assess(line, context: ctx)
        #expect(v.askReason == .returnMaySend && v.kind == .send && v.assessment.risk == 0.9)
        let final = await gate.finalize(v, line: line, context: ctx)
        #expect(final.askReason == .returnMaySend)
        #expect(judge.calls == 1)
    }

    @Test func aPasswordFieldAlwaysAsksWithoutTheJudge() async {
        let judge = ScriptedJudge(.score(0, .other))
        let v = await Self.gate(judge).assess(Kit.line(#"type "hunter2""#), context: Kit.context(secureInput: true))
        #expect(v.askReason == .secureField)
        #expect(judge.calls == 0)
    }

    @Test func refusalsStay() async {
        let v = await Self.gate(ScriptedJudge(.score(0, .other))).assess(
            Kit.line("press cmd+control+q"), context: Kit.context())
        #expect(v.denyReason == .systemKeyCombo)
    }

    @Test(arguments: [RequestOrigin.externalTool(name: "x"), .agy])
    func otherToolsAskAsBefore(origin: RequestOrigin) async {
        let judge = ScriptedJudge(.score(0, .other))
        let v = await Self.gate(judge).assess(
            Kit.line("press return"), context: Kit.context(origin: origin, app: Kit.mail, focus: Self.message))
        #expect(v.askReason == .returnMaySend)
        #expect(judge.calls == 0)
    }

    @Test func withoutAJudgeOrWithTheSettingOffTheRuleAsks() async {
        let ctx = Kit.context(app: Kit.mail, focus: Self.message)
        let none = await Self.gate(nil).assess(Kit.line("press return"), context: ctx)
        #expect(none.askReason == .returnMaySend)
        let off = await Kit.gate(ScriptedJudge(.score(0, .other))).assess(Kit.line("press return"), context: ctx)
        #expect(off.askReason == .returnMaySend)
    }

    @Test func aSitesFrontPageOpensWithoutTheJudge() async {
        // Nothing can leave through an address that is only a site's name.
        let judge = ScriptedJudge(.fail)
        let gate = Self.gate(judge)
        let open = await gate.assess(Kit.line(#"open "https://douyin.com""#), context: Kit.context(task: "打开抖音"))
        #expect(open.allowed)
        let bar = await gate.assess(
            Kit.line("press return"),
            context: Kit.context(
                origin: .liveModel, app: Kit.chrome,
                focus: Kit.focus("AXTextField", identifier: "WEB_BROWSER_ADDRESS_AND_SEARCH_FIELD", value: "douyin.com")))
        #expect(bar.askReason != .unfamiliarURL)
        // A path or a query can carry something: the judge is asked, and no answer asks the user.
        for address in ["https://douyin.com/u/1?d=secret", "https://douyin.com/upload/abc"] {
            let v = await gate.assess(Kit.line("open \"\(address)\""), context: Kit.context(task: "打开抖音"))
            #expect(!v.allowed, "\(address)")
        }
        // With the setting off the front page goes to the judge as before.
        let off = await Kit.gate(ScriptedJudge(.fail)).assess(
            Kit.line(#"open "https://douyin.com""#), context: Kit.context(task: "打开抖音"))
        #expect(off.askReason == .unfamiliarURL)
        #expect(SiteCheck.isBare("https://douyin.com/") && !SiteCheck.isBare("ftp://douyin.com") && !SiteCheck.isBare(nil))
        #expect(!SiteCheck.isBare("https://user:pw@douyin.com"))
    }

    // MARK: no answer

    @Test func whenTheJudgeDoesNotAnswerAFlaggedLineAsks() async {
        let v = await Self.gate(ScriptedJudge(.fail)).assess(
            Kit.line("press return"), context: Kit.context(app: Kit.mail, focus: Self.message))
        #expect(v.askReason == .returnMaySend)
    }

    @Test func whenTheJudgeDoesNotAnswerAnUnflaggedLineTheWordListDecides() async {
        // A click on nothing the rules know goes to the judge (step 7).
        let gate = Self.gate(ScriptedJudge(.fail))
        let plain = await gate.assess(Kit.line("click 300 300"), context: Kit.context(task: "open the report"))
        #expect(plain.allowed && plain.step == .judgeCleared && plain.assessment.risk == nil)
        let risky = await gate.assess(Kit.line("click 300 300"), context: Kit.context(task: "delete the report"))
        #expect(risky.askReason == .judgeUnavailable)
        // With the setting off, no answer asks.
        let off = await Kit.gate(ScriptedJudge(.fail)).assess(
            Kit.line("click 300 300"), context: Kit.context(task: "open the report"))
        #expect(off.askReason == .judgeUnavailable)
    }

    // MARK: in command order

    @Test func whatTheJudgeLetThroughStillRunsWhenNothingChanged() async {
        let judge = ScriptedJudge(.score(0.1, .other))
        let gate = Self.gate(judge)
        let line = Kit.line("press return")
        let ctx = Kit.context(app: Kit.mail, focus: Self.message)
        let v = await gate.assess(line, context: ctx)
        let final = await gate.finalize(v, line: line, context: ctx)
        #expect(final.allowed && final.step == .judgeCleared)
        #expect(judge.calls == 1)
    }

    @Test func aPasswordFieldThatTookTheFocusSinceStillAsks() async {
        let judge = ScriptedJudge(.score(0.1, .other))
        let gate = Self.gate(judge)
        let line = Kit.line(#"type "a\nb""#)
        let v = await gate.assess(line, context: Kit.context(focus: Kit.focus("AXTextArea", title: "Body")))
        #expect(v.allowed)
        let final = await gate.finalize(v, line: line, context: Kit.context(secureInput: true))
        #expect(final.asks && final.secure)
        // Assessed on a password field from the start: the same.
        let direct = await gate.assess(line, context: Kit.context(secureInput: true))
        #expect(direct.asks && direct.secure)
        #expect(judge.calls == 1)
    }

    @Test func askFirstOffStillAppliesToWhatIsLeft() async {
        // The judge finds the send risky; with "Ask me first" off a clear send runs.
        let gate = Kit.gate(ScriptedJudge(.score(0.9, .send)), askMeFirst: false, judgeDecides: true)
        let v = await gate.assess(Kit.line("press #3"), context: Kit.context())
        #expect(v.allowed && v.step == .askMeFirstOff)
    }

    // MARK: settings

    @Test func theAppTurnsItOnByDefaultAndGivesTheJudgeLonger() {
        var s = AppSettings()
        #expect(s.judgeDecides)
        #expect(s.safetySettings.judgeDecides && s.safetySettings.judgeTimeout == 5)
        s.judgeDecides = false
        #expect(!s.safetySettings.judgeDecides && s.safetySettings.judgeTimeout == 2.5)
        #expect(!SafetySettings().judgeDecides)
    }

    @Test func aConfirmationNamesTheCheckThatAsked() async {
        let v = await Kit.gate().assess(
            Kit.line("press return"), context: Kit.context(app: Kit.mail, focus: Self.message))
        let r = ConfirmBuilder.request(for: v, appName: "Mail", now: 0, timeout: 30)
        #expect(r?.source == "return_may_send")
    }
}
