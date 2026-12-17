// Portions derived from Freefall (MIT). See NOTICE.
import Foundation
import Testing
import TestSupport

@testable import AppCore

/// Planning waits a moment for the element table of the frame it plans on;
/// time comes from a manual clock, so nothing really waits.
@Suite struct ElementFeedTests {
    typealias S = SampleElements

    @Test func withNothingReceivedThereIsNoWait() async {
        let feed = ElementFeed(clock: ManualClock())
        #expect(await feed.waitFor(seq: 5, width: S.w, height: S.h, timeout: 0.2) == nil)
    }

    /// The first frame of a task: its table is being read, none arrived yet.
    /// Planning waits for it (within the timeout) instead of going without.
    @Test func theFirstTableIsWaitedForWhileItIsBeingRead() async throws {
        let clock = ManualClock()
        let feed = ElementFeed(clock: clock)
        await feed.readStarted(seq: 1)
        let waiting = Task { await feed.waitFor(seq: 1, width: S.w, height: S.h, timeout: 0.2) }
        #expect(await clock.waitForSleepers(1))
        await feed.put(try S.table(S.field, id: "t1", seq: 1))
        #expect(await waiting.value?.id == "t1")
        #expect(clock.now() == 0)
    }

    @Test func theFirstTableIsWaitedForAtMostTheTimeout() async throws {
        let clock = ManualClock()
        let feed = ElementFeed(clock: clock)
        await feed.readStarted(seq: 1)
        let waiting = Task { await feed.waitFor(seq: 1, width: S.w, height: S.h, timeout: 0.2) }
        #expect(await clock.waitForSleepers(1))
        clock.advance(by: 0.2)
        #expect(await waiting.value == nil)
    }

    /// A read that failed is not waited for: without a table nothing is waited for again.
    @Test func afterAFailedReadThereIsNoWait() async {
        let clock = ManualClock()
        let feed = ElementFeed(clock: clock)
        await feed.readStarted(seq: 1)
        await feed.clear()
        #expect(await feed.waitFor(seq: 1, width: S.w, height: S.h, timeout: 0.2) == nil)
        #expect(clock.sleeperCount == 0)
    }

    @Test func aTableAlreadyReadForTheFrameReturnsAtOnce() async throws {
        let clock = ManualClock()
        let feed = ElementFeed(clock: clock)
        await feed.put(try S.table(S.field, id: "t1", seq: 6))
        #expect(await feed.waitFor(seq: 5, width: S.w, height: S.h, timeout: 0.2)?.id == "t1")
        #expect(clock.sleeperCount == 0)
    }

    @Test func waitsForTheTableOfANewerFrame() async throws {
        let clock = ManualClock()
        let feed = ElementFeed(clock: clock)
        await feed.put(try S.table(S.field, id: "t1", seq: 4))
        let waiting = Task { await feed.waitFor(seq: 5, width: S.w, height: S.h, timeout: 0.2) }
        #expect(await clock.waitForSleepers(1))
        await feed.put(try S.table(S.search, id: "t2", seq: 5))
        #expect(await waiting.value?.id == "t2")
        #expect(clock.now() == 0)  // no time passed
        // Another frame size: nothing to return.
        #expect(await feed.waitFor(seq: 5, width: 999, height: S.h, timeout: 0.2) == nil)
    }

    @Test func anUnchangedUpdateAnswersTheWait() async throws {
        let clock = ManualClock()
        let feed = ElementFeed(clock: clock)
        await feed.put(try S.table(S.field, id: "t1", seq: 1))
        let waiting = Task { await feed.waitFor(seq: 2, width: S.w, height: S.h, timeout: 5) }
        #expect(await clock.waitForSleepers(1))
        #expect(await feed.markUnchanged(tableID: "t1", frameSeq: 2, width: S.w, height: S.h))
        let got = await waiting.value
        #expect(got?.id == "t1" && got?.frameSeq == 2)
    }

    @Test func afterTheTimeoutTheNewestTableOfThatSizeIsUsed() async throws {
        let clock = ManualClock()
        let feed = ElementFeed(clock: clock)
        await feed.put(try S.table(S.field, id: "t1", seq: 4))
        let waiting = Task { await feed.waitFor(seq: 9, width: S.w, height: S.h, timeout: 0.2) }
        #expect(await clock.waitForSleepers(1))
        clock.advance(by: 0.1)
        #expect(clock.sleeperCount == 1)  // still waiting
        clock.advance(by: 0.1)
        let got = await waiting.value
        #expect(got?.id == "t1" && got?.frameSeq == 4)
    }

    @Test func anOlderTableArrivingKeepsTheWaitGoingUntilTheDeadline() async throws {
        let clock = ManualClock()
        let feed = ElementFeed(clock: clock)
        await feed.put(try S.table(S.field, id: "t1", seq: 1))
        let waiting = Task { await feed.waitFor(seq: 9, width: S.w, height: S.h, timeout: 0.3) }
        #expect(await clock.waitForSleepers(1))
        clock.advance(by: 0.1)
        await feed.put(try S.table(S.send, id: "t2", seq: 3))
        // Woken, still too old: it waits again for the time that is left.
        #expect(await clock.waitForSleepers(1))
        clock.advance(by: 0.2)
        #expect(await waiting.value?.id == "t2")
    }

    @Test func cancellingTheWaitEndsIt() async throws {
        let clock = ManualClock()
        let feed = ElementFeed(clock: clock)
        await feed.put(try S.table(S.field, id: "t1", seq: 1))
        let waiting = Task { await feed.waitFor(seq: 9, width: S.w, height: S.h, timeout: 30) }
        #expect(await clock.waitForSleepers(1))
        waiting.cancel()
        #expect(await waiting.value?.id == "t1")
        #expect(clock.now() == 0)
    }
}
