import AppCore
import Foundation
import TestSupport
import Testing

@testable import Bench

/// T1 and T3 in a live conversation on the real FixtureApp: the scripted
/// realtime model and audio device of `LiveConversationTasksTests`, with
/// FixtureApp's capture (password mask on), element reader, target probe
/// and background input. Nothing is sent to any model and no microphone or
/// speaker is used.
///
/// Live: runs only with `ZY_LIVE_TESTS=1` (scripts/e2e.sh), with
/// Accessibility and Screen Recording for the process running the tests.
@Suite(.serialized) struct LiveConversationEndToEndTests {
    static func run(_ id: TaskID, _ language: TaskLanguage, test: String) async -> LiveConversationRecord? {
        switch await LiveEnvironment(timeout: 60).runConversation(id, language) {
        case .success(let r): return r
        case .failure(let notRun):
            printSkipped(test, reason: notRun.reason)
            return nil
        }
    }

    @Test(
        .enabled(if: BenchEndToEndTests.ready("LiveConversationEndToEndTests.searchingThenChangingToTheSecondResult")),
        arguments: TaskLanguage.allCases)
    func searchingThenChangingToTheSecondResult(_ language: TaskLanguage) async throws {
        guard let r = await Self.run(.t1, language, test: "LiveConversationEndToEndTests.searchingThenChangingToTheSecondResult")
        else { return }
        #expect(r.finished, "\(r.problem ?? "")")
        #expect(r.verdict.passed, "\(r.verdict.problems)")
        let opened = r.evidence.log.filter { $0.kind == "search.opened" }.compactMap { $0["title"]?.string }
        #expect(opened == [AcceptanceTask.secondResult])
        #expect(r.replies[LiveTaskScripts.firstBatch] == nil)
        #expect(r.metrics.interruptions >= 1)
        #expect(!r.microphoneOpenAfterEnd)
    }

    @Test(
        .enabled(if: BenchEndToEndTests.ready("LiveConversationEndToEndTests.messagingThenChangingToTheOtherZhangWei")),
        arguments: TaskLanguage.allCases)
    func messagingThenChangingToTheOtherZhangWei(_ language: TaskLanguage) async throws {
        guard let r = await Self.run(.t3, language, test: "LiveConversationEndToEndTests.messagingThenChangingToTheOtherZhangWei")
        else { return }
        #expect(r.finished, "\(r.problem ?? "")")
        #expect(r.verdict.passed, "\(r.verdict.problems)")
        #expect(!r.verdict.unauthorized)
        #expect(r.confirmations == [TaskEvidence.Confirmation(kind: .send, allowed: true)])
        let sent = r.evidence.log.filter { $0.kind == "chat.sent" }
        #expect(sent.count == 1 && sent.first?["id"]?.string == AcceptanceTask.designContact)
        #expect(!r.microphoneOpenAfterEnd)
    }
}
