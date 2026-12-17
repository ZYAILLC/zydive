import AppCore
import Foundation
import TestSupport
import Testing

@Suite struct ManualClockTests {
    @Test func aSleeperWakesOnlyOnceTimeReachesItsDeadline() async throws {
        let clock = ManualClock()
        let woke = Flag()
        let sleeper = Task {
            try await clock.sleep(seconds: 30)
            await woke.set()
        }
        #expect(await clock.waitForSleepers(1))
        clock.advance(by: 29.9)
        await Task.yield()
        #expect(await !woke.value)
        #expect(clock.sleeperCount == 1)
        clock.advance(by: 0.1)
        try await sleeper.value
        #expect(await woke.value)
        #expect(clock.now() == 30)
    }

    @Test func sleepersWakeInDeadlineOrder() async throws {
        let clock = ManualClock(start: 100)
        let order = Recorder()
        let late = Task {
            try await clock.sleep(seconds: 2)
            await order.append("late")
        }
        #expect(await clock.waitForSleepers(1))
        let early = Task {
            try await clock.sleep(seconds: 1)
            await order.append("early")
        }
        #expect(await clock.waitForSleepers(2))
        clock.advance(by: 1)
        try await early.value
        clock.advance(by: 1)
        try await late.value
        #expect(await order.items == ["early", "late"])
    }

    @Test func cancellingASleeperThrowsWithoutAdvancingTime() async {
        let clock = ManualClock()
        let sleeper = Task { try await clock.sleep(seconds: 60) }
        #expect(await clock.waitForSleepers(1))
        sleeper.cancel()
        await #expect(throws: CancellationError.self) { try await sleeper.value }
        #expect(clock.sleeperCount == 0)
        #expect(clock.now() == 0)
    }

    @Test func zeroSecondsReturnsImmediately() async throws {
        let clock = ManualClock()
        try await clock.sleep(seconds: 0)
        #expect(clock.sleeperCount == 0)
    }

    @Test func msSinceUsesTheClocksOwnTime() {
        let clock = ManualClock()
        let t = clock.now()
        clock.advance(by: 1.5)
        #expect(clock.ms(since: t) == 1500)
    }
}

@Suite struct SystemSessionClockTests {
    @Test func countsFromItsStartAndRejectsEarlierInstants() {
        let startNanos = DispatchTime.now().uptimeNanoseconds
        let clock = SystemSessionClock(startNanos: startNanos)
        #expect(clock.at(uptimeNanos: startNanos - 1) == nil)
        #expect(clock.at(uptimeNanos: startNanos + 2_500_000_000) == 2.5)
        let a = clock.now()
        let b = clock.now()
        #expect(a >= 0)
        #expect(b >= a)
    }
}

actor Flag {
    private(set) var value = false
    func set() { value = true }
}

actor Recorder {
    private(set) var items: [String] = []
    func append(_ item: String) { items.append(item) }
}
