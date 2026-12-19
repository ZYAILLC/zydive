import Foundation
import Testing

@testable import AppCore

/// "Ask me first" turned off: only clear sends and recoverable deletes run
/// without asking; refusals never change; external origins always ask.
@Suite struct AskMeFirstTests {
    static let externalOrigins: [RequestOrigin] = [.externalTool(name: "SomeTool"), .agy, .liveModel]

    /// The verdict for `text` with the switch off, for `origin`.
    static func off(
        _ text: String, origin: RequestOrigin = .user, judge: ScriptedJudge = ScriptedJudge(.score(0.1, .other)),
        _ ctx: (inout PolicyContext) -> Void = { _ in }
    ) async -> GateVerdict {
        var c = Kit.context(origin: origin)
        ctx(&c)
        return await Kit.gate(judge, askMeFirst: false).assess(Kit.line(text), context: c)
    }

    // MARK: what no longer asks

    @Test func aClearSendRunsWithoutAsking() async {
        let button = await Self.off("press #3")
        #expect(button.allowed && button.step == .askMeFirstOff)
        let combo = await Self.off("press cmd+return")
        #expect(combo.allowed)
        let chat = await Self.off("press return") {
            $0.app = Kit.wechat
            $0.focus = Kit.focus("AXTextArea", title: "Input")
        }
        #expect(chat.allowed)
        let judged = await Self.off("press delete", judge: ScriptedJudge(.score(0.9, .send)))
        #expect(judged.allowed)
    }

    @Test func aRecoverableDeleteRunsWithoutAsking() async {
        let trash = await Self.off("press cmd+delete")
        #expect(trash.allowed && trash.step == .askMeFirstOff)
        let judged = await Self.off("press delete", judge: ScriptedJudge(.score(0.9, .delete)))
        #expect(judged.allowed)
    }

    // MARK: what still asks

    @Test func quittingAndClosingStillAsk() async {
        #expect(await Self.off("press cmd+q").askReason == .riskyKeyCombo)
        #expect(await Self.off("press cmd+w").askReason == .riskyKeyCombo)
        // Close beats delete when both are down.
        let both = await Kit.gate(askMeFirst: false).assess(
            Kit.line(.press(keys: ["cmd", "delete", "q"])), context: Kit.context())
        #expect(both.kind == .quit && both.asks)
        #expect(await Self.off("press delete", judge: ScriptedJudge(.score(0.9, .quit))).asks)
    }

    @Test func payingAndCredentialsStillAsk() async {
        #expect(await Self.off("press #9").askReason == .riskyName(.pay))
        #expect(await Self.off("press delete", judge: ScriptedJudge(.score(0.9, .pay))).asks)
        #expect(await Self.off("press delete", judge: ScriptedJudge(.score(0.9, .credential))).asks)
        // An unnamed payment button the judge rated: still asks.
        let unnamed = await Self.off("press #5", judge: ScriptedJudge(.score(0.95, .pay))) { $0.webArea = [5: false] }
        #expect(unnamed.askReason == .judged(.pay))
    }

    @Test func typingIntoAPasswordFieldStillAsksAndHidesTheText() async {
        let v = await Self.off(#"type "hunter2""#) {
            $0.focus = Kit.focus("AXTextField", title: "Password", subrole: "AXSecureTextField")
        }
        #expect(v.askReason == .secureField)
        let request = ConfirmBuilder.request(for: v, appName: "Mail", now: 0, timeout: 30)
        #expect(request?.preview == nil)
    }

    @Test func deletingForGoodAndEmptyingTheTrashStillAsk() async {
        #expect(await Self.off("press cmd+shift+delete").asks)
        #expect(await Self.off("press cmd+option+delete").asks)
        // An OK button in a "cannot be undone" dialog.
        #expect(await Self.off("press #4").asks)
        let emptyTrash = await Self.off("click 100 200") {
            $0.pointHit = Kit.hit(100, 200, role: "AXButton", title: "Empty Trash")
        }
        #expect(emptyTrash.asks && emptyTrash.permanent)
        let chinese = await Self.off("click 100 200") { $0.pointHit = Kit.hit(100, 200, role: "AXButton", title: "彻底删除") }
        #expect(chinese.asks)
    }

    @Test func newWebSitesTheJudgeFindsRiskyStillAsk() async {
        let risky = ScriptedJudge(.score(0.9, .other))
        let v = await Self.off(#"open "https://upload-files.com/x?d=1""#, judge: risky) { $0.taskText = "summarise this page" }
        #expect(v.askReason == .unfamiliarURL)
        let bar = await Self.off("press return", judge: risky) {
            $0.app = Kit.chrome
            $0.focus = Kit.focus("AXTextField", identifier: "WEB_BROWSER_ADDRESS_AND_SEARCH_FIELD", value: "leak.com/?q=secret")
        }
        #expect(bar.askReason == .unfamiliarURL)
        // One it finds harmless runs.
        let fine = await Self.off(#"open "https://www.google.com""#) { $0.taskText = "打开谷歌" }
        #expect(fine.allowed)
    }

    @Test func unknownOrOtherKindsStillAsk() async {
        // The judge gave no kind, or `other`.
        #expect(await Self.off("press delete", judge: ScriptedJudge(.score(0.9, nil))).asks)
        #expect(await Self.off("press delete", judge: ScriptedJudge(.score(0.9, .other))).asks)
        // No judge answer.
        #expect(await Self.off("press delete", judge: ScriptedJudge(.fail)).askReason == .judgeUnavailable)
        // Multi-line text, unknown focus.
        #expect(await Self.off(#"type "a\nb""#).askReason == .multilineText)
        #expect(await Self.off("press return").askReason == .unknownFocus)
    }

    @Test func withoutAJudgeTheLocalWordListStillAsks() async {
        let gate = Kit.gate(nil, askMeFirst: false)
        let v = await gate.assess(Kit.line("press a"), context: Kit.context(task: "send the invoice"))
        #expect(v.askReason == .localWordList)
    }

    @Test func refusalsNeverChange() async {
        #expect(await Self.off(#"type "rm -rf ~""#).denyReason == .dangerousTerminalText)
        #expect(await Self.off("press control+cmd+q").denyReason == .systemKeyCombo)
    }

    // MARK: external origins

    @Test(arguments: AskMeFirstTests.externalOrigins)
    func externalOriginsAlwaysAsk(_ origin: RequestOrigin) async {
        #expect(await Self.off("press #3", origin: origin).askReason == .riskyName(.send))
        #expect(await Self.off("press cmd+delete", origin: origin).askReason == .riskyKeyCombo)
        #expect(await Self.off("press cmd+return", origin: origin).asks)
        #expect(await Self.off("press delete", origin: origin, judge: ScriptedJudge(.score(0.9, .send))).asks)
    }

    @Test(arguments: AskMeFirstTests.externalOrigins)
    func externalOriginsBehaveTheSameWithTheSwitchOnOrOff(_ origin: RequestOrigin) async {
        for text in ["press #3", "press cmd+delete", "press cmd+q", "press #2", "move 1 1", #"type #1 "hi""#] {
            var c = Kit.context(origin: origin)
            c.webArea = [2: false]
            let on = await Kit.gate(askMeFirst: true).assess(Kit.line(text), context: c)
            let off = await Kit.gate(askMeFirst: false).assess(Kit.line(text), context: c)
            #expect(on.decision == off.decision && on.step == off.step, "\(text)")
        }
    }

    @Test func externalOriginsAreNotChangedWhenFinalized() async {
        let gate = Kit.gate(askMeFirst: false)
        let ctx = Kit.context(origin: .agy)
        let line = Kit.line("press #3")
        let v = await gate.assess(line, context: ctx)
        let f = await gate.finalize(v, line: line, context: ctx)
        #expect(f.askReason == .riskyName(.send))
    }

    @Test func theUserIsAskedAgainAfterTurningItBackOn() async {
        let gate = Kit.gate(askMeFirst: false)
        #expect(await gate.assess(Kit.line("press #3"), context: Kit.context()).allowed)
        await gate.update(settings: SafetySettings(askMeFirst: true))
        #expect(await gate.assess(Kit.line("press #3"), context: Kit.context()).asks)
    }

    @Test func finalizeKeepsTheSkippedConfirmationSkipped() async {
        let gate = Kit.gate(askMeFirst: false)
        let line = Kit.line("press #3")
        let v = await gate.assess(line, context: Kit.context())
        let f = await gate.finalize(v, line: line, context: Kit.context())
        #expect(f.allowed && f.step == .askMeFirstOff)
    }

    @Test func theOffNoticeNamesWhatRunsAndWhatStillAsks() {
        let keys = AskMeFirst.offNotice.map(\.key)
        #expect(keys.contains("settings.safety.askMeFirst.offNotice.runs"))
        #expect(keys.contains("settings.safety.askMeFirst.offNotice.stillAsks"))
        #expect(keys.contains("settings.safety.askMeFirst.offNotice.otherTools"))
    }

    @Test func stillAsksTable() {
        #expect(!AskMeFirst.stillAsks(reason: .returnMaySend, kind: .send, permanent: false))
        #expect(!AskMeFirst.stillAsks(reason: .riskyKeyCombo, kind: .delete, permanent: false))
        #expect(AskMeFirst.stillAsks(reason: .riskyKeyCombo, kind: .delete, permanent: true))
        #expect(AskMeFirst.stillAsks(reason: .secureField, kind: .send, permanent: false))
        #expect(AskMeFirst.stillAsks(reason: .unfamiliarURL, kind: .send, permanent: false))
        for kind in [RiskKind.pay, .credential, .quit, .other] {
            #expect(AskMeFirst.stillAsks(reason: .judged(kind), kind: kind, permanent: false))
        }
        #expect(AskMeFirst.stillAsks(reason: .judgeUnavailable, kind: nil, permanent: false))
        #expect(!AskMeFirst.applies(to: .agy) && !AskMeFirst.applies(to: .externalTool(name: "x")))
        #expect(AskMeFirst.applies(to: .user) && AskMeFirst.applies(to: .routine))
    }
}
