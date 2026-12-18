import AppCore
import Foundation
import Testing

@Suite struct IslandUserGateTests {
    func request() -> ConfirmRequest {
        ConfirmRequest(
            kind: .send, reason: .riskyKeyCombo, title: LocalizedText("island.confirm.send.titleBare"),
            consequence: LocalizedText("island.confirm.send.consequence"),
            allowLabel: LocalizedText("island.confirm.send.allow"),
            refuseLabel: LocalizedText("island.confirm.send.refuse"), target: "", appName: nil, preview: nil,
            deadline: 30, timeout: 30)
    }

    func waitUntilWaiting(_ gate: IslandUserGate, _ n: Int = 1) async {
        for _ in 0..<1000 where gate.waitingCount < n { await Task.yield() }
    }

    @Test func theUsersAnswerIsReturned() async {
        let gate = IslandUserGate()
        let r = request()
        async let answer = gate.confirm(r)
        await waitUntilWaiting(gate)
        gate.resolve(r.id, .allow)
        #expect(await answer == .allow)
        #expect(gate.waitingCount == 0)
    }

    /// Answering another request id does nothing; a second answer is ignored.
    @Test func onlyTheMatchingRequestIsAnswered() async {
        let gate = IslandUserGate()
        let r = request()
        async let answer = gate.confirm(r)
        await waitUntilWaiting(gate)
        gate.resolve(UUID(), .allow)
        #expect(gate.waitingCount == 1)
        gate.resolve(r.id, .refuse)
        gate.resolve(r.id, .allow)
        #expect(await answer == .refuse)
    }

    /// A stopped or timed-out task never counts as a yes.
    @Test func cancellingIsNotAYes() async {
        let gate = IslandUserGate()
        let r = request()
        let task = Task { await gate.confirm(r) }
        await waitUntilWaiting(gate)
        task.cancel()
        #expect(await task.value == .timeout)

        let early = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await gate.confirm(r)
        }
        #expect(await early.value == .timeout)
    }

    @Test func endingTheTaskReleasesEveryWaiter() async {
        let gate = IslandUserGate()
        let q = QuestionRequest(question: "Which one?", options: ["A", "B"])
        async let confirm = gate.confirm(request())
        async let choice = gate.choose(q)
        await waitUntilWaiting(gate, 2)
        gate.cancelAll()
        #expect(await confirm == .timeout)
        #expect(await choice == nil)
    }

    @Test func questionsReturnTheAnswer() async {
        let gate = IslandUserGate()
        let q = QuestionRequest(question: "Which one?", options: ["A", "B"])
        async let choice = gate.choose(q)
        await waitUntilWaiting(gate)
        gate.resolve(q.id, answer: "B")
        #expect(await choice == "B")
    }
}
