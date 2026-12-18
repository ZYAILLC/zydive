import Foundation
import TestSupport
import Testing

@testable import AppCore

/// The guide's step rows: what the engine sends and what the island shows.
@Suite struct GuideStepsTests {
    static let three = [PlanStep("Open Network"), PlanStep("Choose Manually"), PlanStep("Enter the address")]

    @Test func rowsFollowThePlanAndOnlyChangesAreSent() {
        var p = GuideProgress()
        let first = p.take(Self.three)
        #expect(first == [
            StepUpdate(id: 1, text: "Open Network", status: .active),
            StepUpdate(id: 2, text: "Choose Manually", status: .pending),
            StepUpdate(id: 3, text: "Enter the address", status: .pending),
        ])
        #expect(p.current?.number == 1)
        #expect(p.take(Self.three).isEmpty, "nothing new")
        var steps = Self.three
        #expect(GuideProgress.finishCurrent(&steps)?.number == 1)
        #expect(p.take(steps) == [
            StepUpdate(id: 1, text: "Open Network", status: .done),
            StepUpdate(id: 2, text: "Choose Manually", status: .active),
        ])
        #expect(p.current?.text == "Choose Manually")
    }

    @Test func aNewPlanKeepsFinishedStepsAndDropsTheRest() {
        var p = GuideProgress()
        _ = p.take(Self.three)
        let done = [PlanStep("Open Network", done: true), PlanStep("Choose Manually"), PlanStep("Enter the address")]
        _ = p.take(done)
        p.replacing(done)
        let updates = p.take([PlanStep("Open Wi-Fi details")])
        #expect(updates == [
            StepUpdate(id: 2, text: "Open Wi-Fi details", status: .active),
            StepUpdate(id: 3, text: "Enter the address", status: .skipped),
        ])
        #expect(p.current?.number == 1, "numbered within the new plan, as the model writes task done N")
        #expect(p.rows.map(\.text) == ["Open Network", "Open Wi-Fi details"])
    }

    @Test func everyStepDoneLeavesNoCurrentStep() {
        var steps = [PlanStep("Only step")]
        var p = GuideProgress()
        _ = p.take(steps)
        _ = GuideProgress.finishCurrent(&steps)
        #expect(GuideProgress.finishCurrent(&steps) == nil)
        _ = p.take(steps)
        #expect(p.current == nil)
        #expect(p.rows == [StepUpdate(id: 1, text: "Only step", status: .done)])
    }

    // MARK: the island

    func presenter(_ mode: RunMode, _ events: [EngineEvent]) -> IslandPresenter {
        var p = IslandPresenter()
        p.beginTask("set a fixed IP", mode: mode, at: 0)
        for e in events { p.apply(e, at: 1) }
        return p
    }

    @Test func theIslandShowsTheModelsStepTitlesWithACounter() {
        let p = presenter(.guide, [
            .state(.working),
            .step(StepUpdate(id: 1, text: "Open Network", status: .done)),
            .step(StepUpdate(id: 2, text: "Enter a fixed IP address", status: .active)),
            .step(StepUpdate(id: 3, text: "Click OK", status: .pending)),
        ])
        #expect(p.phase == .guide)
        #expect(p.guideSteps.current?.text == "Enter a fixed IP address")
        #expect(p.guideSteps.progress?.current == 2)
        #expect(p.guideSteps.progress?.total == 3)
        // The acting step list (command lines only) stays empty.
        #expect(p.steps.isEmpty)
    }

    @Test func actingModesNeverShowFreeTextAsAStep() {
        let p = presenter(.background, [.state(.working), .step(StepUpdate(id: 1, text: "Enter a fixed IP address", status: .active))])
        #expect(p.guideSteps.rows.isEmpty)
        #expect(p.steps.rows.first?.title == StepPhrase.text(.other))
    }

    @Test func skippedStepsLongTitlesAndSecretsAreLeftOut() {
        var s = GuideSteps()
        s.apply(StepUpdate(id: 1, text: "Open Network", status: .done))
        s.apply(StepUpdate(id: 2, text: "Old step", status: .skipped))
        s.apply(StepUpdate(id: 3, text: "Enter your password here", status: .pending))
        s.apply(StepUpdate(id: 4, text: String(repeating: "Very long step ", count: 10) + "\nsecond line", status: .active))
        #expect(s.rows.map(\.id) == [1, 4])
        #expect(s.current?.id == 4)
        #expect(s.current.map { $0.text.count <= GuideSteps.maxText } == true)
        #expect(s.current?.text.contains("\n") == false)
        #expect(s.progress?.current == 2 && s.progress?.total == 2)
        // All done: the last one stays shown.
        s.apply(StepUpdate(id: 4, text: "Last", status: .done))
        #expect(s.current?.id == 4)
        // A new task starts empty.
        var p = presenter(.guide, [.step(StepUpdate(id: 1, text: "A", status: .active))])
        p.apply(.finished(TaskOutcome(state: .done, summary: "ok", failure: nil)), at: 2)
        p.openInput()
        #expect(p.guideSteps.rows.isEmpty)
    }
}
