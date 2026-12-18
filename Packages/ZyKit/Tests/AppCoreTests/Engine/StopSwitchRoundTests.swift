import Foundation
import TestSupport
import Testing

@testable import AppCore

/// After Esc twice or the Stop button, no new round goes to the model, even
/// when the loop reaches its next round before the stop sequence reaches
/// the engine.
@Suite struct StopSwitchRoundTests {
    @Test func noRoundIsPlannedOnceTheStopSwitchTripped() async throws {
        let stopSwitch = StopSwitch()
        let h = try await Harness(
            [.lines("scroll 640 400 0 3"), .lines("scroll 640 400 0 3"), .lines("done \"read\"")], judge: EngineJudge(),
            stopSwitch: stopSwitch)
        // Not attached: the stop sequence never calls this engine's stop.
        await h.show()
        await h.start("read the page")
        #expect(await h.drive { h.recording.performed.count == 1 })
        _ = stopSwitch.trip(.doubleEscape)
        await h.show(changed: Harness.small)
        let end = await h.finish(upTo: 30)
        #expect(end?.reason == .stopped)
        #expect(h.fake.requests.count == 1, "nothing more was sent to the model")
        #expect(h.recording.performedLines == ["scroll 640 400 0 3"])
    }

    @Test func aNewTaskFromTheUserRearmsAndRuns() async throws {
        let stopSwitch = StopSwitch()
        _ = stopSwitch.trip(.stopButton)
        let h = try await Harness(
            [.lines("scroll 640 400 0 3"), .lines("done \"read\"")], judge: EngineJudge(), stopSwitch: stopSwitch)
        await h.show()
        await h.start("read the page")
        #expect(!stopSwitch.isStopped)
        await h.show(changed: Harness.small)
        #expect(await h.drive { h.recording.performed.count == 1 })
        let end = await h.finish(upTo: 60)
        #expect(end?.reason != .stopped)
    }
}
