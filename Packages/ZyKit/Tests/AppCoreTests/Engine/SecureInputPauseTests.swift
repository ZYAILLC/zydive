import Foundation
import Synchronization
import TestSupport
import Testing

@testable import AppCore

extension EventLog {
    var pauses: [PauseReason] {
        all.compactMap { if case .paused(let r) = $0.event { r } else { nil } }
    }
}

/// While macOS secure input is on (a password field has focus) the event
/// tap does not see keys, so Esc twice may not work: only the step the user
/// already allowed runs, then the task pauses until Continue or Stop.
@Suite struct SecureInputPauseTests {
    static let send = el(1, "AXButton", title: "Send")

    @Test func secureInputOnMeansAnUnconfirmedLineDoesNotRunAndTheTaskPauses() async throws {
        let h = try await Harness([
            FakeReply([.text("scroll 640 400 0 3\n"), .delay(2), .text("scroll 640 400 0 -3\n"), .stall])
        ])
        await h.show()
        await h.start("read the page")
        #expect(await h.drive { h.recording.performed.count == 1 })
        h.probe.set { $0.secure = true }
        #expect(await h.drive(upTo: 5) { await h.state() == .paused })
        await h.clock.advance(by: 10, step: 0.5)
        #expect(h.recording.performedLines == ["scroll 640 400 0 3"])
        #expect(h.log.pauses == [.secureInput])
        #expect(h.fake.requests.count == 1)
    }

    @Test func nothingIsPlannedWhileSecureInputIsOnAndContinueResumesOnceItIsOff() async throws {
        let h = try await Harness([.lines("scroll 640 400 0 3"), .lines("done \"read\"")], judge: EngineJudge())
        h.probe.set { $0.secure = true }
        await h.show()
        await h.start("read the page")
        #expect(await h.drive(upTo: 5) { await h.state() == .paused })
        #expect(h.fake.requests.isEmpty)
        // Continue while it is still on: paused again, nothing planned or run.
        await h.engine.resume()
        #expect(await h.drive(upTo: 5) { h.log.pauses.count == 2 })
        #expect(await h.state() == .paused)
        #expect(h.fake.requests.isEmpty && h.recording.calls.isEmpty)
        // Off, then Continue: the task goes on from a new screenshot.
        h.probe.set { $0.secure = false }
        await h.engine.resume()
        await h.show(changed: Harness.small)
        let end = await h.finish()
        #expect(end?.outcome.state == .done)
        #expect(h.recording.performedLines == ["scroll 640 400 0 3"])
        #expect(h.context(0).contains("secure input"))
    }

    @Test func theConfirmedLineRunsOnceThenTheTaskPauses() async throws {
        let users = ScriptedUsers(.hold)
        let h = try await Harness(
            [.lines("press #1", "scroll 640 400 0 3"), .lines("done \"sent\"")], judge: EngineJudge(), users: users)
        await h.show(elements: [Self.send])
        await h.start("send the reply")
        #expect(await h.drive { await h.state() == .confirming })
        // A password field took the focus while the confirmation waited.
        h.probe.set { $0.secure = true }
        await h.engine.secureInputChanged(true)
        users.answer(.allow)
        #expect(await h.drive(upTo: 5) { await h.state() == .paused })
        await h.clock.advance(by: 5, step: 0.5)
        #expect(h.recording.performedLines == ["press #1"])
        #expect(h.log.pauses == [.secureInput])

        h.probe.set { $0.secure = false }
        await h.engine.secureInputChanged(false)
        await h.engine.resume()
        await h.show(changed: Harness.small)
        let end = await h.finish()
        #expect(end?.outcome.state == .done)
        #expect(h.recording.performedLines == ["press #1"])
        #expect(h.fake.requests.count == 2)
        #expect(h.context(1).contains("secure input"))
    }

    @Test func stopWorksWhilePausedForSecureInput() async throws {
        let h = try await Harness([.lines("scroll 640 400 0 3")])
        h.probe.set { $0.secure = true }
        await h.show()
        await h.start("read the page")
        #expect(await h.drive(upTo: 5) { await h.state() == .paused })
        await h.engine.stop()
        #expect(await h.state() == .stopped)
        #expect(await h.drive(upTo: 1) { h.log.finished.last?.outcome.state == .stopped })
        #expect(h.recording.calls.isEmpty)
    }

    @Test func typingTheUserDidNotAllowIsStoppedWhenSecureInputComesOn() async throws {
        let h = try await Harness(
            [.lines(#"type "a long note""#, "done \"typed\"")], judge: EngineJudge(), inputDuration: 1)
        h.probe.set { $0.focus = RecheckAfterAllowTests.message }
        await h.show()
        await h.start("write a note")
        #expect(await h.drive(step: 0.01) { h.recording.inFlightCount == 1 })
        #expect(h.users.confirms.isEmpty)
        await h.engine.secureInputChanged(true)
        #expect(h.recording.isStopped)
        #expect(await h.drive(upTo: 5) { await h.state() == .paused })
        #expect(h.recording.performed.isEmpty)
        #expect(h.log.pauses == [.secureInput])
    }

    @Test func theWatchFeedsTheEngineInOrder() async throws {
        let h = try await Harness([FakeReply([.text("scroll 640 400 0 3\n"), .stall])])
        await h.show()
        await h.start("read the page")
        #expect(await h.drive { h.recording.performed.count == 1 })
        let (changes, feed) = AsyncStream<Bool>.makeStream()
        let follow = Task { await h.engine.followSecureInput(changes) }
        feed.yield(true)
        #expect(await h.drive(upTo: 5) { await h.state() == .paused })
        feed.yield(false)
        feed.finish()
        await follow.value
        #expect(await !h.engine.secureInputSeen)
    }

    @Test func dryRunsDoNotPauseForSecureInput() async throws {
        let h = try await Harness([.lines("click 100 200", "done \"listed\"")])
        h.probe.set { $0.secure = true }
        await h.show()
        await h.start("plan it", mode: .dryRun)
        let end = await h.finish()
        #expect(end?.outcome.state == .done)
        #expect(h.log.pauses.isEmpty)
    }
}

/// The engine's own end-to-end check of the re-check after Allow: the focus
/// moves while the confirmation waits, so the line is not run and the round
/// is planned again.
@Suite struct ConfirmRecheckLoopTests {
    @Test func theFocusMovesWhileTheConfirmationWaitsSoTheLineIsPlannedAgain() async throws {
        let users = ScriptedUsers(.hold)
        let judge = EngineJudge()
        judge.state.withLock { $0.risk = { _ in JudgeAnswer(score: 0.9, kind: .send) } }
        let h = try await Harness(
            [.lines(#"type "see you at 5""#), .lines("done \"nothing typed\"")], judge: judge, users: users)
        h.probe.set { $0.focus = RecheckAfterAllowTests.message }
        await h.show()
        await h.start("answer Ann")
        #expect(await h.drive { await h.state() == .confirming })
        h.probe.set { $0.focus = RecheckAfterAllowTests.search }
        users.answer(.allow)
        await h.show(changed: Harness.small)
        let end = await h.finish()
        #expect(end?.outcome.state == .done)
        #expect(h.recording.calls.isEmpty)
        #expect(h.fake.requests.count == 2)
        #expect(h.context(1).contains("stale_target"))
        #expect(h.context(1).contains("focus moved"))
    }
}
