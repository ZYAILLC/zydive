import Foundation
import Testing

@testable import AppCore

/// The rendered prompts, locked against the files in `Tests/fixtures/prompts`.
/// A change to any prompt text shows up here as a failing snapshot.
@Suite struct PromptSnapshotTests {
    typealias S = PromptSamples

    @Test func executePromptInPixels() throws {
        try Snapshot.check(SystemPrompt.execute(PromptOptions()), "execute-pixels")
    }

    @Test func executePromptOnTheGridWithElementsDrawingsAndLanguage() throws {
        let options = PromptOptions(coordinates: .norm1000, hasElements: true, drawingsVisible: true, userLanguage: "zh-Hans")
        try Snapshot.check(SystemPrompt.execute(options), "execute-grid-elements-zh")
    }

    @Test func guidePromptWithElements() throws {
        try Snapshot.check(SystemPrompt.guide(PromptOptions(hasElements: true)), "guide-elements")
    }

    @Test func guidePromptOnTheGrid() throws {
        try Snapshot.check(SystemPrompt.guide(PromptOptions(coordinates: .norm1000)), "guide-grid")
    }

    @Test func doneCheckPrompt() throws {
        let q = JudgeQuestion.done(goal: "Reply to Lin Yue that Friday works")
        let context = JudgeContext(frame: S.frame, table: S.table, targetPoint: nil)
        try Snapshot.check(
            JudgePrompt.instructions(for: q) + "\n---\n" + JudgePrompt.text(for: q, context: context), "judge-done")
    }

    @Test func riskJudgePrompt() throws {
        let q = JudgeQuestion.risk(action: "press #3")
        let context = JudgeContext(frame: S.frame, table: S.table, targetPoint: (x: 550, y: 54))
        try Snapshot.check(
            JudgePrompt.instructions(for: q) + "\n---\n" + JudgePrompt.text(for: q, context: context), "judge-risk")
    }

    @Test func planCheckPrompt() throws {
        let q = JudgeQuestion.planStillValid(plan: "1. Open the reply 2. Write the answer 3. Send")
        let context = JudgeContext(frame: S.frame, table: S.table, targetPoint: nil)
        try Snapshot.check(
            JudgePrompt.instructions(for: q) + "\n---\n" + JudgePrompt.text(for: q, context: context), "judge-plan")
    }

    @Test func fullContext() throws {
        try Snapshot.check(ContextBuilder.build(S.fullContext), "context-full")
    }

    @Test func dryRunPromptIsTheExecutePromptAndGuideHasItsOwn() {
        let o = PromptOptions(hasElements: true)
        #expect(SystemPrompt.forMode(.dryRun, o) == SystemPrompt.execute(o))
        #expect(SystemPrompt.forMode(.background, o) == SystemPrompt.execute(o))
        #expect(SystemPrompt.forMode(.takeover, o) == SystemPrompt.execute(o))
        #expect(SystemPrompt.forMode(.guide, o) == SystemPrompt.guide(o))
        #expect(SystemPrompt.guide(o) != SystemPrompt.execute(o))
    }
}
