import AppCore
import Foundation
import Testing

@testable import Providers

@Suite struct RealtimeCallLedgerTests {
    let click = ToolCall(id: "call_1", name: "act", arguments: .object(["lines": .array([.string("click @\"Send\"")])]))

    @Test func aCallIsHandedOutOnceAndItsAnswerReplaysRepeats() {
        var ledger = RealtimeCallLedger()
        #expect(ledger.arrive(click) == .new)
        #expect(ledger.arrive(click) == .running)
        let result: JSONValue = .object(["ok": .bool(true)])
        #expect(ledger.answer("call_1", result) == .send)
        #expect(ledger.arrive(click) == .answered(result))
        #expect(ledger.answer("call_1", .object(["ok": .bool(false)])) == .duplicate)
        #expect(ledger.arrive(click) == .answered(result), "a second answer never replaces the first")
    }

    @Test func answersToCallsNeverHandedOutAreNotSent() {
        var ledger = RealtimeCallLedger()
        #expect(ledger.answer("call_x", .null) == .unknown)
        #expect(ledger.arrive(ToolCall(id: "call_x", name: "say", arguments: .object([:]))) == .new)
    }

    @Test func onlyTheNewestAnswersAreKept() {
        var ledger = RealtimeCallLedger()
        for i in 0...RealtimeCallLedger.keptAnswers {
            let call = ToolCall(id: "c\(i)", name: "say", arguments: .object([:]))
            _ = ledger.arrive(call)
            _ = ledger.answer(call.id, .number(Double(i)))
        }
        #expect(ledger.arrive(ToolCall(id: "c\(RealtimeCallLedger.keptAnswers)", name: "say", arguments: .object([:]))) != .new)
        #expect(ledger.arrive(ToolCall(id: "c1", name: "say", arguments: .object([:]))) != .new)
        #expect(ledger.arrive(ToolCall(id: "c0", name: "say", arguments: .object([:]))) == .new, "the oldest answer is forgotten")
    }
}

@Suite struct RealtimeHistoryTests {
    func call(_ id: String) -> ToolCall { ToolCall(id: id, name: "act", arguments: .object(["lines": .array([.string("press enter")])])) }

    @Test func replayKeepsOrderAndPairsOutputsWithTheirCalls() {
        var h = RealtimeHistory()
        h.add(.user("search for Jev"))
        h.add(.call(call("c1")))
        h.add(.output(callID: "c1", .object(["ok": .bool(true)])))
        h.add(.assistant("Searching."))
        h.add(.user("   "))
        #expect(
            h.replay(running: [])
                == [.user("search for Jev"), .call(call("c1")), .output(callID: "c1", .object(["ok": .bool(true)])), .assistant("Searching.")])
    }

    @Test func aTightBudgetDropsOldEntriesButNeverARunningCall() {
        var h = RealtimeHistory()
        h.budget = 120
        h.add(.call(call("old")))
        h.add(.call(call("done")))
        h.add(.output(callID: "done", .object(["ok": .bool(true)])))
        for i in 0..<10 { h.add(.user(String(repeating: "x", count: 10) + "\(i)")) }
        let replay = h.replay(running: ["old"])
        #expect(replay.first == .call(call("old")), "the running call goes back so its output finds it")
        #expect(!replay.contains(.call(call("done"))))
        #expect(!replay.contains { if case .output = $0 { true } else { false } }, "no output without its call")
        #expect(replay.last == .user("xxxxxxxxxx9"))
    }
}
