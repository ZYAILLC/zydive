import Foundation
import Synchronization
import Testing

@testable import AppCore

@Suite struct StopSwitchTests {
    /// Collects what happened, in order.
    final class Log: Sendable {
        private let items = Mutex<[String]>([])
        func add(_ s: String) { items.withLock { $0.append(s) } }
        var all: [String] { items.withLock { $0 } }
    }

    @Test func theFlagIsSetBeforeAnyHookRuns() async {
        let stop = StopSwitch()
        let log = Log()
        stop.register(.releaseInput) {
            log.add(stop.isStopped ? "release (stopped)" : "release (still armed)")
        }
        #expect(!stop.isStopped)
        let task = stop.trip(.doubleEscape)
        // Set on return, before the hooks had a chance to run.
        #expect(stop.isStopped && stop.stopReason == .doubleEscape)
        await task?.value
        #expect(log.all == ["release (stopped)"])
    }

    @Test func hooksRunInTheStopSequenceOrder() async {
        let stop = StopSwitch()
        let log = Log()
        // Registered out of order, several per stage.
        for stage in StopSwitch.Stage.allCases.reversed() {
            stop.register(stage) {
                try? await Task.sleep(nanoseconds: 1_000)
                log.add("\(stage.rawValue)a")
            }
            stop.register(stage) { log.add("\(stage.rawValue)b") }
        }
        #expect(await stop.stop(.stopButton))
        let stages = log.all.map { Int(String($0.dropLast()))! }
        #expect(stages == stages.sorted())
        #expect(Set(log.all).count == StopSwitch.Stage.allCases.count * 2)
        #expect(
            StopSwitch.Stage.allCases == [
                .releaseInput, .cancelModelRequests, .cancelConfirmations, .clearQueue, .stopSpeech, .clearDrawings,
                .stopAgents,
            ])
    }

    @Test func aSecondTripDoesNothingUntilRearmed() async {
        let stop = StopSwitch()
        let count = Mutex(0)
        stop.register(.clearQueue) { count.withLock { $0 += 1 } }
        #expect(await stop.stop(.doubleEscape))
        #expect(await stop.stop(.stopButton) == false)
        #expect(stop.stopReason == .doubleEscape)
        #expect(count.withLock { $0 } == 1)
        stop.rearm()
        #expect(!stop.isStopped && stop.tripCount == 1)
        #expect(await stop.stop(.signal))
        #expect(count.withLock { $0 } == 2 && stop.tripCount == 2)
    }

    @Test func removedHooksDoNotRun() async {
        let stop = StopSwitch()
        let log = Log()
        let token = stop.register(.stopSpeech) { log.add("speech") }
        stop.register(.clearDrawings) { log.add("drawings") }
        stop.remove(token)
        await stop.stop(.quit)
        #expect(log.all == ["drawings"])
    }

    /// The trip actions run on the tripping thread before `trip` returns,
    /// after the flag is set and before any hook; removed ones do not run.
    @Test func tripActionsRunBeforeTripReturnsAndBeforeTheHooks() async {
        let stop = StopSwitch()
        let log = Log()
        stop.register(.releaseInput) { log.add("hook") }
        stop.onTrip { log.add(stop.isStopped ? "action (stopped)" : "action (still armed)") }
        let removed = stop.onTrip { log.add("removed") }
        stop.remove(removed)
        let task = stop.trip(.stopButton)
        #expect(log.all == ["action (stopped)"])
        await task?.value
        #expect(log.all == ["action (stopped)", "hook"])
        // A second trip while stopped runs nothing.
        #expect(stop.trip(.doubleEscape) == nil)
        #expect(log.all.count == 2)
    }

    /// A poster that checks a flag the trip action clears, as the input
    /// backend's stop flag works: after the trip no event goes out, and the
    /// last one leaves well within 50 ms of the trip.
    @Test func noEventGoesOutAfterTheTrip() async {
        let stop = StopSwitch()
        let mayPost = Mutex(true)
        stop.onTrip { mayPost.withLock { $0 = false } }
        let posted = Mutex<[ContinuousClock.Instant]>([])
        let started = Mutex(false)
        let poster = Task.detached {
            while mayPost.withLock({ $0 }) {
                posted.withLock { $0.append(.now) }
                started.withLock { $0 = true }
                await Task.yield()
            }
        }
        while !started.withLock({ $0 }) { await Task.yield() }
        let trippedAt = ContinuousClock.now
        stop.trip(.doubleEscape)
        await poster.value
        let afterTrip = posted.withLock { $0.filter { $0 > trippedAt } }
        // At most the event that had already passed its check may still leave.
        #expect(afterTrip.count <= 1)
        if let last = afterTrip.last { #expect(last - trippedAt < .milliseconds(50)) }
    }

    @Test func theSharedSwitchIsOneObject() {
        #expect(StopSwitch.shared === StopSwitch.shared)
    }
}
