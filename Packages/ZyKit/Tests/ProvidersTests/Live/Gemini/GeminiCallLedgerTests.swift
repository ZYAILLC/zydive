import AppCore
import Foundation
import Testing

@testable import Providers

/// No tool call runs twice: not when the service delivers an id again, not
/// when a resumed session repeats a call that already ran, and a cancelled
/// call's answer is never sent.
@Suite struct GeminiCallLedgerTests {
    let click = LiveToolCall(id: "c1", name: "act", arguments: .object(["lines": .array([.string("click @\"Send\"")])]))
    let ok: JSONValue = .object(["ok": .bool(true)])

    func runs(_ incoming: GeminiCallLedger.Incoming) -> Bool {
        if case .run = incoming { true } else { false }
    }

    @Test func anIdDeliveredAgainNeverRunsAgainAndGetsTheSameAnswer() {
        var ledger = GeminiCallLedger()
        #expect(runs(ledger.receive(click, hasID: true, epoch: 1, resumed: false)))
        // Again while it is still running: nothing to do, the answer follows.
        #expect(ledger.receive(click, hasID: true, epoch: 1, resumed: false) == .ignore)
        let sent = ledger.answer("c1", result: ok, epoch: 1, connected: true)
        #expect(sent == [.response(key: "c1", id: "c1", name: "act", result: ok)])
        sent.forEach { ledger.sent($0) }
        // Again after it finished (a later connection): the same answer, no run.
        #expect(
            ledger.receive(click, hasID: true, epoch: 2, resumed: true)
                == .answerAgain(.response(key: "c1", id: "c1", name: "act", result: ok)))
        #expect(ledger.repeated == 2)
        // Answering twice sends nothing more.
        #expect(ledger.answer("c1", result: ok, epoch: 2, connected: true).isEmpty)
    }

    @Test func aResumedSessionRepeatingACallGetsTheEarlierResult() {
        var ledger = GeminiCallLedger()
        ledger.noteHandle()
        #expect(runs(ledger.receive(click, hasID: true, epoch: 1, resumed: false)))
        ledger.answer("c1", result: ok, epoch: 1, connected: true).forEach { ledger.sent($0) }
        // Dropped before a newer handle: the resumed state does not have the
        // call, and the model asks for the same click under a new id.
        var again = click
        again.id = "c9"
        #expect(
            ledger.receive(again, hasID: true, epoch: 2, resumed: true)
                == .answerAgain(.response(key: "c1", id: "c9", name: "act", result: ok)))
        // Only once: a third identical call is a new request.
        var third = click
        third.id = "c10"
        #expect(runs(ledger.receive(third, hasID: true, epoch: 2, resumed: true)))
    }

    @Test func aReplayOfARunningCallWaitsForItsAnswer() {
        var ledger = GeminiCallLedger()
        #expect(runs(ledger.receive(click, hasID: true, epoch: 1, resumed: false)))
        var again = click
        again.id = "c2"
        #expect(ledger.receive(again, hasID: true, epoch: 2, resumed: true) == .ignore)
        // The original finishes on the new connection: the replay's id is
        // answered; the original id is unknown there, so no note either.
        #expect(
            ledger.answer("c1", result: ok, epoch: 2, connected: true)
                == [.response(key: "c1", id: "c2", name: "act", result: ok)])
    }

    @Test func callsInTheSavedStateOrAFreshSessionAreNotReplays() {
        var ledger = GeminiCallLedger()
        #expect(runs(ledger.receive(click, hasID: true, epoch: 1, resumed: false)))
        ledger.answer("c1", result: ok, epoch: 1, connected: true).forEach { ledger.sent($0) }
        // A fresh session (no handle) knows nothing: the same words from the user are a new request.
        var fresh = click
        fresh.id = "c2"
        #expect(runs(ledger.receive(fresh, hasID: true, epoch: 2, resumed: false)))
        // A handle after the answer: the saved state has the call.
        ledger.answer("c2", result: ok, epoch: 2, connected: true).forEach { ledger.sent($0) }
        ledger.noteHandle()
        var later = click
        later.id = "c3"
        #expect(runs(ledger.receive(later, hasID: true, epoch: 3, resumed: true)))
    }

    @Test func anAnswerForACallTheNewConnectionDoesNotKnowBecomesANote() {
        var ledger = GeminiCallLedger()
        #expect(runs(ledger.receive(click, hasID: true, epoch: 1, resumed: false)))
        // Finished while reconnecting: kept.
        #expect(ledger.answer("c1", result: ok, epoch: 1, connected: false).isEmpty)
        let flushed = ledger.afterReconnect(epoch: 2)
        guard flushed.count == 1, case .note(let key, let text) = flushed[0] else {
            Issue.record("expected one note, got \(flushed)")
            return
        }
        #expect(key == "c1")
        #expect(text.contains("act call already ran"))
        #expect(text.contains("\"ok\":true"))
        flushed.forEach { ledger.sent($0) }
        #expect(ledger.afterReconnect(epoch: 2).isEmpty)
    }

    @Test func anAnswerThatFailedToSendIsSentAfterTheReconnect() {
        var ledger = GeminiCallLedger()
        #expect(runs(ledger.receive(click, hasID: true, epoch: 1, resumed: false)))
        let first = ledger.answer("c1", result: ok, epoch: 1, connected: true)
        first.forEach { ledger.unsent($0) }
        // The new connection delivers the id again: a real response then,
        // and nothing more after the reconnect.
        #expect(
            ledger.receive(click, hasID: true, epoch: 2, resumed: true)
                == .answerAgain(.response(key: "c1", id: "c1", name: "act", result: ok)))
        #expect(ledger.afterReconnect(epoch: 2).isEmpty)
    }

    @Test func aCancelledCallsAnswerIsNeverSent() {
        var ledger = GeminiCallLedger()
        #expect(runs(ledger.receive(click, hasID: true, epoch: 1, resumed: false)))
        #expect(ledger.cancel(["c1", "unknown"]) == ["c1"])
        #expect(!ledger.isOpen("c1"))
        #expect(ledger.answer("c1", result: ok, epoch: 1, connected: true).isEmpty)
        #expect(ledger.receive(click, hasID: true, epoch: 2, resumed: true) == .ignore)
    }

    @Test func callsWithoutAnIdRunAndAreAnsweredByName() {
        var ledger = GeminiCallLedger()
        let say = LiveToolCall(id: "", name: "say", arguments: .object(["text": .string("Done")]))
        guard case .run(let first) = ledger.receive(say, hasID: false, epoch: 1, resumed: false),
            case .run(let second) = ledger.receive(say, hasID: false, epoch: 1, resumed: false)
        else {
            Issue.record("calls without ids should run")
            return
        }
        #expect(first.id != second.id)
        #expect(
            ledger.answer(first.id, result: ok, epoch: 1, connected: true)
                == [.response(key: first.id, id: nil, name: "say", result: ok)])
    }

    @Test func forgottenCallsStillNeverRunAgain() {
        var ledger = GeminiCallLedger(capacity: 2)
        for n in 1...5 {
            let call = LiveToolCall(id: "id\(n)", name: "find", arguments: .object(["target": .string("t\(n)")]))
            #expect(runs(ledger.receive(call, hasID: true, epoch: 1, resumed: false)))
            ledger.answer(call.id, result: ok, epoch: 1, connected: true).forEach { ledger.sent($0) }
        }
        let first = LiveToolCall(id: "id1", name: "find", arguments: .object(["target": .string("t1")]))
        #expect(ledger.receive(first, hasID: true, epoch: 1, resumed: false) == .ignore)
    }
}
