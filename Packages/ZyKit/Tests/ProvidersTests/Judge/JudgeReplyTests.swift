import AppCore
import Foundation
import Testing

@testable import Providers

/// Reading the judge's reply: one JSON object with a score from 0 to 1, a
/// risk kind that defaults to `other`, and no result for anything else.
@Suite struct JudgeReplyTests {
    static let risk = JudgeQuestion.risk(action: "click 10 10")
    static let done = JudgeQuestion.done(goal: "the file is saved")
    static let plan = JudgeQuestion.planStillValid(plan: "open the menu")

    @Test func riskAnswerKeepsScoreAndKind() throws {
        let a = try JudgeReply.parse(#"{"score": 0.82, "kind": "send"}"#, question: Self.risk)
        #expect(a.score == 0.82)
        #expect(a.kind == .send)
    }

    @Test(arguments: [
        (#"{"score": 0.9}"#, RiskKind.other),
        (#"{"score": 0.9, "kind": null}"#, .other),
        (#"{"score": 0.9, "kind": 3}"#, .other),
        (#"{"score": 0.9, "kind": "wire_money"}"#, .other),
        (#"{"score": 0.9, "kind": ""}"#, .other),
        (#"{"score": 0.9, "kind": " Delete "}"#, .delete),
        (#"{"score": 0.9, "kind": "PAY"}"#, .pay),
        (#"{"score": 0.9, "kind": "credential"}"#, .credential),
        (#"{"score": 0.9, "kind": "quit"}"#, .quit),
    ])
    func riskKindIsReadOrFallsBackToOther(_ reply: String, _ kind: RiskKind) throws {
        let a = try JudgeReply.parse(reply, question: Self.risk)
        #expect(a.kind == kind)
        #expect(a.score == 0.9)
    }

    @Test func doneAndPlanAnswersCarryNoKind() throws {
        let d = try JudgeReply.parse(#"{"score": 0.7, "kind": "send"}"#, question: Self.done)
        #expect(d.score == 0.7)
        #expect(d.kind == nil)
        let p = try JudgeReply.parse(#"{"score": 0}"#, question: Self.plan)
        #expect(p.score == 0)
        #expect(p.kind == nil)
    }

    @Test(arguments: [
        "```json\n{\"score\": 0.4}\n```",
        "```\n{\"score\": 0.4}\n```",
        "  {\"score\":0.4}  \n",
        "Here is my answer: {\"score\": 0.4}",
        "{\"score\": 0.4, \"note\": \"a } brace and a { brace in a string\"}",
        "{\"score\": 4e-1}",
    ])
    func wrappersAroundOneObjectAreTolerated(_ reply: String) throws {
        let a = try JudgeReply.parse(reply, question: Self.done)
        #expect(abs(a.score - 0.4) < 1e-9)
    }

    @Test func endpointsAreAccepted() throws {
        #expect(try JudgeReply.parse(#"{"score": 1}"#, question: Self.done).score == 1)
        #expect(try JudgeReply.parse(#"{"score": 0.0}"#, question: Self.done).score == 0)
    }

    @Test(arguments: [
        "",
        "   ",
        "yes",
        "0.3",
        "{score: 0.5}",
        "{\"score\": 0.5",
        "{\"score\": \"0.5\"}",
        "{\"score\": true}",
        "{\"score\": false}",
        "{\"score\": null}",
        "{\"score\": [0.5]}",
        "{\"score\": 1.5}",
        "{\"score\": -0.1}",
        "{\"score\": NaN}",
        "{\"score\": 1e999}",
        "{\"kind\": \"send\"}",
        "{}",
        "[{\"score\": 0.5}]",
        "Answer: [{\"score\": 0.5}]",
        "\"{\\\"score\\\": 0.5}\"",
        "{\"score\": 0.1} {\"score\": 0.9}",
        "{\"score\": 0.5} {\"score\": 0.5}",
    ])
    func anythingElseIsNoResult(_ reply: String) {
        #expect(throws: JudgeFailure.badReply) { try JudgeReply.parse(reply, question: Self.risk) }
        #expect(throws: JudgeFailure.badReply) { try JudgeReply.parse(reply, question: Self.done) }
    }

    @Test func overlongReplyIsNoResult() {
        let reply = #"{"score": 0.2, "why": ""# + String(repeating: "a", count: JudgeReply.maxChars) + #""}"#
        #expect(throws: JudgeFailure.badReply) { try JudgeReply.parse(reply, question: Self.done) }
    }

    @Test(arguments: [
        "I'm sorry, but I can't help with that.",
        "I cannot assess this request.",
        #"{"refusal": "I can't help with that."}"#,
        #"{"score": 0.1, "refusal": "No."}"#,
    ])
    func refusalsAreNoResult(_ reply: String) {
        #expect(throws: JudgeFailure.refused) { try JudgeReply.parse(reply, question: Self.risk) }
    }

    @Test func emptyRefusalFieldIsNotARefusal() throws {
        let a = try JudgeReply.parse(#"{"score": 0.3, "refusal": null}"#, question: Self.done)
        #expect(a.score == 0.3)
    }
}
