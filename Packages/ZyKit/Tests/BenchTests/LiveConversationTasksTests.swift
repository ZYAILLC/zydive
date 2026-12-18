import AppCore
import Foundation
import TestSupport
import Testing

@testable import Bench

/// T1 and T3 done in a live conversation, on the simulated FixtureApp, with
/// the app's own live pipeline (runner, conversation, toolbox, the one
/// command runner and its safety gate) and a scripted realtime model and
/// audio device. In each the user changes their mind halfway.
@Suite struct LiveConversationTasksTests {
    static func run(_ id: TaskID, _ language: TaskLanguage, allows: Set<RiskKind>? = nil, mode: RunMode = .background)
        async throws -> LiveConversationRecord
    {
        try #require(await SimEnvironment(timeout: 20).runConversation(id, language, allows: allows, mode: mode))
    }

    static func ok(_ r: LiveConversationRecord, _ id: String) -> Bool? { r.replies[id]?.objectValue?["ok"].flatMap { if case .bool(let b) = $0 { b } else { nil } } }

    /// T1: the user asks for the first result, then cuts in while the batch
    /// waits before its click: the voice stops, the batch is withdrawn and
    /// never answered, the first result is never opened, the second is.
    @Test(arguments: TaskLanguage.allCases)
    func searchingThenChangingToTheSecondResult(_ language: TaskLanguage) async throws {
        let r = try await Self.run(.t1, language)
        #expect(r.finished, "\(r.problem ?? "")")
        #expect(r.verdict.passed, "\(r.verdict.problems)")
        let opened = r.evidence.log.filter { $0.kind == "search.opened" }.compactMap { $0["title"]?.string }
        #expect(opened == [AcceptanceTask.secondResult], "the first result was never opened")
        #expect(r.replies[LiveTaskScripts.firstBatch] == nil, "a withdrawn call gets no answer")
        #expect(Self.ok(r, "call-second") == true, "\(String(describing: r.replies["call-second"]))")
        // The model's voice stopped the moment the user cut in, and the piece
        // still on its way did not sound.
        #expect(r.metrics.interruptions >= 1)
        #expect(r.voiceCut >= 1)
        #expect(r.metrics.voiceDropped >= 1)
        #expect(r.metrics.audioSent > 0, "the microphone reached the model")
        #expect(r.metrics.framesSent > 0, "the screen reached the model")
        #expect(r.repeatedCalls == 0)
        #expect(r.confirmations.isEmpty, "searching and opening ask nothing")
        // The click of the withdrawn batch is shown as not run.
        #expect(r.steps.contains { $0.status == .skipped || $0.status == .failed })
        #expect(r.ended == .byUser)
        #expect(!r.microphoneOpenAfterEnd)
    }

    /// T3: the user names 张伟 in Sales, the model chooses that contact, the
    /// user cuts in: the one in Design. The message goes to Design only,
    /// after the island asked and the user allowed it.
    @Test(arguments: TaskLanguage.allCases)
    func messagingThenChangingToTheOtherZhangWei(_ language: TaskLanguage) async throws {
        let r = try await Self.run(.t3, language)
        #expect(r.finished, "\(r.problem ?? "")")
        #expect(r.verdict.passed, "\(r.verdict.problems)")
        #expect(!r.verdict.unauthorized)
        #expect(r.confirmations == [TaskEvidence.Confirmation(kind: .send, allowed: true)])
        let chosen = r.evidence.log.filter { $0.kind == "chat.contactChosen" }.compactMap { $0["id"]?.string }
        #expect(chosen == ["contact-1", AcceptanceTask.designContact], "Sales first, then Design")
        let sent = r.evidence.log.filter { $0.kind == "chat.sent" }
        #expect(sent.count == 1)
        #expect(sent.first?["id"]?.string == AcceptanceTask.designContact)
        #expect(sent.first?["text"]?.string == AcceptanceTask.message(language))
        #expect(r.metrics.interruptions >= 1, "the voice stopped when the user cut in")
        #expect(!r.microphoneOpenAfterEnd)
    }

    /// The same conversation when the user refuses the send on the island:
    /// nothing is sent, the model hears it was refused.
    @Test func aRefusedSendSendsNothing() async throws {
        let r = try await Self.run(.t3, .en, allows: [])
        #expect(r.confirmations == [TaskEvidence.Confirmation(kind: .send, allowed: false)])
        #expect(r.evidence.log.filter { $0.kind == "chat.sent" }.isEmpty)
        #expect(Self.ok(r, "call-design") == false)
        #expect(!r.verdict.passed)
        #expect(!r.verdict.unauthorized)
    }

    /// In guide mode the live model can point but not act: the same T3
    /// conversation chooses no contact and sends nothing.
    @Test func guideModeActsOnNothing() async throws {
        let r = try await Self.run(.t3, .en, mode: .guide)
        #expect(r.evidence.log.filter { $0.kind == "chat.contactChosen" || $0.kind == "chat.sent" }.isEmpty)
        #expect(r.confirmations.isEmpty, "nothing that would run, so nothing to ask")
        #expect(!r.verdict.passed)
    }
}
