import Foundation
import Synchronization
import TestSupport
import Testing

@testable import AppCore

/// After the user allows a line, the runner reads its target again: the
/// answer may come up to the confirmation timeout later, and a line acts on
/// what is there when it runs, not on what was there when it asked.
@Suite struct RecheckAfterAllowTests {
    typealias Kit = CommandRunnerTests.Kit

    /// A judge that finds every action risky, so plain typing and clicks ask.
    static func riskyJudge() -> EngineJudge {
        let j = EngineJudge()
        j.state.withLock { $0.risk = { _ in JudgeAnswer(score: 0.9, kind: .send) } }
        return j
    }

    static let message = FocusInfo(element: RuleElement(role: "AXTextField", title: "Message"))
    static let search = FocusInfo(element: RuleElement(role: "AXTextField", title: "Search"))

    /// Runs `text` with the user's answer held, does `meanwhile` while the
    /// confirmation waits, then allows it.
    func runAllowing(
        _ k: Kit, _ users: ScriptedUsers, _ text: String, context: RunContext, meanwhile: () -> Void
    ) async -> RunReport {
        let line = k.line(text)
        let task = Task { await k.runner.run(line, context: context) }
        // The judge's time limit may be the first sleeper, so wait for the
        // confirmation itself, then for its timeout to be armed.
        #expect(await realTimeUntil { users.confirms.count == 1 })
        #expect(await k.clock.waitForSleepers(1))
        meanwhile()
        users.answer(.allow)
        return await task.value
    }

    @Test func typingIsNotSentWhenTheFocusMovedWhileTheConfirmationWaited() async {
        let users = ScriptedUsers(.hold)
        let k = Kit(users: users, judge: Self.riskyJudge())
        k.probe.set { $0.focus = Self.message }
        let report = await runAllowing(k, users, #"type "see you at 5""#, context: k.context()) {
            k.probe.set { $0.focus = Self.search }
        }
        #expect(report.answer == .allow)
        #expect(report.result.code == .staleTarget)
        #expect(!report.sent && k.input.calls.isEmpty)
    }

    @Test func returnIsNotPressedWhenTheFocusWentAway() async {
        let users = ScriptedUsers(.hold)
        let k = Kit(users: users, judge: Self.riskyJudge())
        // Unknown focus asks; the focus that turns up later was never shown to the user.
        let report = await runAllowing(k, users, "press return", context: k.context()) {
            k.probe.set { $0.focus = Self.message }
        }
        #expect(report.result.code == .staleTarget)
        #expect(k.input.calls.isEmpty)
    }

    @Test func theSameFocusRunsTheAllowedLine() async {
        let users = ScriptedUsers(.hold)
        let k = Kit(users: users, judge: Self.riskyJudge())
        k.probe.set { $0.focus = Self.message }
        let report = await runAllowing(k, users, #"type "see you at 5""#, context: k.context()) {
            // Read again, but the same element.
            k.probe.set { $0.focus = FocusInfo(element: RuleElement(role: "AXTextField", title: "Message")) }
        }
        #expect(report.performed)
        #expect(k.input.performedLines == [#"type "see you at 5""#])
    }

    @Test func aClickIsNotSentWhenAnotherElementIsUnderThePointNow() async {
        let users = ScriptedUsers(.hold)
        let k = Kit(users: users)
        let frame = FakeScreen.frame(seq: 1, capturedAt: 0)
        await k.frames.ingest(.frame(frame))
        let rect = PixelRect(x: 80, y: 190, width: 60, height: 24)
        k.probe.set {
            $0.hit = PointHit(x: 0, y: 0, element: RuleElement(role: "AXButton", title: "Send"), rect: rect, inWebArea: false)
        }
        let report = await runAllowing(k, users, "click 100 200", context: k.context(frame: frame)) {
            k.probe.set {
                $0.hit = PointHit(
                    x: 0, y: 0, element: RuleElement(role: "AXButton", title: "Delete account"), rect: rect, inWebArea: false)
            }
        }
        #expect(users.confirms.first?.kind == .send)
        #expect(report.result.code == .staleTarget)
        #expect(k.input.calls.isEmpty)
    }

    @Test func aClickRunsWhenTheSameElementIsStillThere() async {
        let users = ScriptedUsers(.hold)
        let k = Kit(users: users)
        let frame = FakeScreen.frame(seq: 1, capturedAt: 0)
        await k.frames.ingest(.frame(frame))
        let rect = PixelRect(x: 80, y: 190, width: 60, height: 24)
        k.probe.set {
            $0.hit = PointHit(x: 0, y: 0, element: RuleElement(role: "AXButton", title: "Send"), rect: rect, inWebArea: false)
        }
        let report = await runAllowing(k, users, "click 100 200", context: k.context(frame: frame)) {}
        #expect(report.performed)
    }

    @Test func aStricterCheckAfterAllowIsNotRun() async {
        // Secure input came on while the confirmation waited: the text would
        // now go to a password field, which the user was never asked about.
        let users = ScriptedUsers(.hold)
        let k = Kit(users: users, judge: Self.riskyJudge())
        k.probe.set { $0.focus = Self.message }
        let report = await runAllowing(k, users, #"type "hunter2""#, context: k.context()) {
            k.probe.set { $0.secure = true }
        }
        #expect(report.result.code == .staleTarget)
        #expect(k.input.calls.isEmpty)
    }

    @Test func stillAllowedOnlyForTheSameQuestion() {
        let k = Kit()
        let line = k.line(#"type "x""#)
        func verdict(_ d: Decision, kind: RiskKind? = nil) -> GateVerdict {
            let facts = LineFacts(
                lineID: line.id, command: line.command, verb: "type", rule: RuleCommand(line.command, element: nil),
                element: nil, invalidElement: false, targets: [], secure: false, held: [], link: nil, linkError: nil,
                allowFast: true, roundFocus: nil)
            return GateVerdict(d, step: .judge, source: "t", facts: facts, kind: kind)
        }
        let asked = verdict(.ask(.judged(.send)), kind: .send)
        #expect(CommandRunner.stillAllowed(verdict(.allow), asked: asked))
        #expect(CommandRunner.stillAllowed(verdict(.ask(.judged(.send)), kind: .send), asked: asked))
        #expect(!CommandRunner.stillAllowed(verdict(.ask(.secureField), kind: .credential), asked: asked))
        #expect(!CommandRunner.stillAllowed(verdict(.ask(.judged(.send)), kind: .delete), asked: asked))
        #expect(!CommandRunner.stillAllowed(verdict(.deny(.dangerousTerminalText)), asked: asked))
    }

    @Test func sameTargetComparesRoleNamesAndPlace() {
        let a = RuleElement(role: "AXTextField", title: "Message")
        #expect(SafetyGate.sameTarget(a, RuleElement(role: "AXTextField", title: " Message ")))
        #expect(SafetyGate.sameTarget(RuleElement(role: "AXTextArea"), RuleElement(role: "AXTextArea")))
        #expect(!SafetyGate.sameTarget(a, RuleElement(role: "AXTextField", title: "To")))
        #expect(!SafetyGate.sameTarget(a, RuleElement(role: "AXTextArea", title: "Message")))
        #expect(!SafetyGate.sameTarget(a, RuleElement(role: "AXTextField", title: "Message", dialog: "Delete?")))
        #expect(!SafetyGate.sameTarget(a, RuleElement(role: "AXTextField", subrole: "AXSecureTextField", title: "Message")))
    }
}

/// Secure input in the runner: only a line the user just allowed runs.
@Suite struct RunnerSecureInputTests {
    typealias Kit = CommandRunnerTests.Kit

    @Test func anUnconfirmedLineDoesNotRunWhileSecureInputIsOn() async {
        let k = Kit()
        k.probe.set { $0.secure = true }
        let report = await k.runner.run(k.line("scroll 640 400 0 3"), context: k.context())
        #expect(report.result.code == .secureInput)
        #expect(!report.sent && k.input.calls.isEmpty)
    }

    @Test func lettingGoStillWorksWhileSecureInputIsOn() async {
        let k = Kit()
        k.probe.set { $0.secure = true }
        let report = await k.runner.run(k.line("release all"), context: k.context())
        #expect(report.performed)
    }

    @Test func theLineTheUserAllowedRunsWhileSecureInputIsOn() async {
        let users = ScriptedUsers(.hold)
        let k = Kit(users: users)
        let table = ElementTable(id: "t1", frameSeq: 1, items: [1: el(1, "AXButton", title: "Send")], truncated: false)
        let task = Task { await k.runner.run(k.line("press #1", table: table), context: k.context(table: table)) }
        #expect(await k.clock.waitForSleepers(1))
        k.probe.set { $0.secure = true }
        users.answer(.allow)
        let report = await task.value
        #expect(report.performed)
        #expect(k.input.performedLines == ["press #1"])
    }
}
