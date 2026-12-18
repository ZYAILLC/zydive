import Foundation
import TestSupport
import Testing

@testable import AppCore

/// The pieces the realtime tools lean on: the grounder on the task model,
/// the verifier on the judge, delegated tasks on the agent session. Fake
/// models only; no frame leaves the process.
@Suite struct LiveServicesTests {
    static func frame() -> Frame { FakeScreen.frame(seq: 7, width: 1280, height: 800) }

    @Test func theGrounderReadsOneClickLineInPixels() async throws {
        let planner = FakePlanner([.lines("Sure.", "click 640 200")])
        let point = try await PlannerGrounder(planner: planner).locate("the blue square", in: Self.frame())
        #expect(point == FramePoint(x: 640, y: 200))
        let request = try #require(planner.requests.first)
        #expect(request.context.contains("the blue square"))
        #expect(request.context.contains("1280x800"))
        #expect(request.table == nil)
    }

    @Test func theGrounderConvertsGridCoordinates() async throws {
        let info = ModelInfo(vendor: "fake", model: "g", displayName: "G", seesImages: true, coordinates: .norm1000)
        let planner = FakePlanner([.lines("click 500 250")], info: info)
        let point = try await PlannerGrounder(planner: planner).locate("x", in: Self.frame())
        #expect(point == FramePoint(x: 640, y: 200))
    }

    @Test func theGrounderFindsNothingWhenTheModelSaysSoOrCannotSee() async throws {
        let planner = FakePlanner([.lines("say \"not found\"")])
        #expect(try await PlannerGrounder(planner: planner).locate("x", in: Self.frame()) == nil)
        let blind = FakePlanner(
            [.lines("click 1 1")],
            info: ModelInfo(vendor: "fake", model: "t", displayName: "T", seesImages: false, coordinates: .pixels))
        #expect(try await PlannerGrounder(planner: blind).locate("x", in: Self.frame()) == nil)
        #expect(blind.requests.isEmpty)
        // A point outside the frame is no answer either.
        let outside = FakePlanner([.lines("click 5000 10")])
        #expect(try await PlannerGrounder(planner: outside).locate("x", in: Self.frame()) == nil)
    }

    @Test func theVerifierIsTheJudgesCompletionQuestion() async throws {
        let judge = EngineJudge(done: 0.3)
        let p = try await JudgeChecker(judge: judge).check("Is the file saved?", frame: Self.frame())
        #expect(p == 0.3)
        let asked = judge.state.withLock { $0.asked }
        guard case .done(let goal)? = asked.first else {
            Issue.record("not a completion question")
            return
        }
        #expect(goal == "Is the file saved?")
        let broken = EngineJudge(done: 7)
        await #expect(throws: (any Error).self) {
            _ = try await JudgeChecker(judge: broken).check("x", frame: Self.frame())
        }
    }

    @Test func aDelegatedTaskWithoutAModelIsRefused() async {
        let rig = await AgentSessionTests.Rig()
        let tasks = SessionLiveTasks(session: rig.session) { rig.request($0, models: .failure(.noModel)) }
        guard case .refused = await tasks.delegate("sort the screenshots by date") else {
            Issue.record("not refused")
            return
        }
    }

    @Test func aSingleStepIsNotDelegatedAsTheUsersOwnInstantCommand() async {
        let rig = await AgentSessionTests.Rig()
        let planner = FakePlanner([.lines("done \"ok\"")], clock: rig.clock)
        let tasks = SessionLiveTasks(session: rig.session) {
            rig.request($0, models: AgentSessionTests.models(planner))
        }
        for text in ["scroll down", "press cmd+c", "stop"] {
            guard case .refused = await tasks.delegate(text) else {
                Issue.record("\(text) was delegated")
                continue
            }
        }
        #expect(await !rig.session.isRunning)
        #expect(rig.recording.calls.isEmpty)
        #expect(planner.requests.isEmpty)
    }

    @Test func aDelegatedTaskRunsOnTheTaskLoopAndReportsItsEnd() async {
        let rig = await AgentSessionTests.Rig()
        await rig.showFrame()
        let planner = FakePlanner([.lines("done \"Sorted 8 files\"")], clock: rig.clock)
        let tasks = SessionLiveTasks(session: rig.session) {
            rig.request($0, models: AgentSessionTests.models(planner))
        }
        guard case .started(let finished) = await tasks.delegate("sort the screenshots by date") else {
            Issue.record("not started")
            return
        }
        #expect(await tasks.isRunning())
        let outcome = Task { await finished() }
        var t = 0.0
        while t < 120, await rig.session.isRunning {
            await rig.clock.advance(by: 0.05, step: 0.05)
            try? await Task.sleep(nanoseconds: 100_000)
            t += 0.05
        }
        let o = await outcome.value
        #expect(o.summary == "Sorted 8 files")
        #expect(planner.requests.first?.context.contains("sort the screenshots by date") == true)
        let status = await tasks.status()
        #expect(status.last == "no task is running")
    }
}
