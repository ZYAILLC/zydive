import AppCore
import Foundation
import MacBridge
import TestSupport
import Testing

/// A reader whose reads wait until the test releases them.
actor GatedReader: ElementReading {
    private(set) var requests: [UInt32] = []
    private var gates: [CheckedContinuation<Void, Never>] = []
    private var failing: Set<UInt32> = []

    func failing(_ seq: UInt32) { failing.insert(seq) }

    func read(_ request: ElementReadRequest) async -> ElementRead {
        requests.append(request.frameSeq)
        await withCheckedContinuation { gates.append($0) }
        if failing.contains(request.frameSeq) {
            return ElementRead(outcome: .unavailable(.notResponding), seconds: 0.2)
        }
        // Frames 1 and 2 list the same elements (same table id).
        let id = request.frameSeq <= 2 ? "e1" : "e\(request.frameSeq)"
        let info = UIElementInfo(id: 1, role: "AXButton", title: "Send", rect: PixelRect(x: 10, y: 10, width: 50, height: 20))
        let table = ElementTable(
            id: id, frameSeq: request.frameSeq, items: [1: info], truncated: false, width: request.mapping.shotW,
            height: request.mapping.shotH)
        return ElementRead(outcome: .table(table, unchanged: id == "e1" && request.frameSeq == 2), seconds: 0.05)
    }

    var waiting: Int { gates.count }

    func releaseOne() {
        guard !gates.isEmpty else { return }
        gates.removeFirst().resume()
    }
}

@Suite struct ElementRefresherTests {
    static let target = TargetProcess(pid: 4242, startedAt: Date(timeIntervalSince1970: 1), bundleID: nil)

    static func request(_ seq: UInt32) -> ElementReadRequest {
        ElementReadRequest(frameSeq: seq, mapping: WalkFixtures.mapping, target: target)
    }

    /// Waits (yielding, no real sleep) until the reader holds `n` reads.
    static func waitForReads(_ reader: GatedReader, _ n: Int) async -> Bool {
        for _ in 0..<100_000 {
            if await reader.waiting >= n { return true }
            await Task.yield()
        }
        return false
    }

    @Test func framesArrivingDuringAReadCollapseToTheNewest() async throws {
        let reader = GatedReader()
        let feed = ElementFeed(clock: ManualClock())
        let refresher = ElementRefresher(reader: reader, feed: feed)

        await refresher.frameArrived(Self.request(3))
        #expect(await Self.waitForReads(reader, 1))
        for seq: UInt32 in [4, 5, 6] { await refresher.frameArrived(Self.request(seq)) }
        await reader.releaseOne()
        #expect(await Self.waitForReads(reader, 1))
        await reader.releaseOne()
        await refresher.drain()

        #expect(await reader.requests == [3, 6])
        #expect(await refresher.skipped == 2)
        #expect(await refresher.timings == [0.05, 0.05])
        let store = await feed.store
        #expect(store.tables.map(\.id) == ["e3", "e6"])
        #expect(store.latest?.frameSeq == 6)
    }

    @Test func anUnchangedTableMovesOnToTheNewFrameUnderTheSameId() async throws {
        let reader = GatedReader()
        let feed = ElementFeed(clock: ManualClock())
        let refresher = ElementRefresher(reader: reader, feed: feed)
        for seq: UInt32 in [1, 2] {
            await refresher.frameArrived(Self.request(seq))
            #expect(await Self.waitForReads(reader, 1))
            await reader.releaseOne()
            await refresher.drain()
        }
        let store = await feed.store
        #expect(store.tables.map(\.id) == ["e1"])
        #expect(store.latest?.frameSeq == 2)
        let waited = await feed.waitFor(seq: 2, width: 1000, height: 800, timeout: 0)
        #expect(waited?.id == "e1")
    }

    @Test func aFailedReadLeavesNoOldTableToActOn() async throws {
        let reader = GatedReader()
        await reader.failing(4)
        let feed = ElementFeed(clock: ManualClock())
        let refresher = ElementRefresher(reader: reader, feed: feed)
        await refresher.frameArrived(Self.request(3))
        #expect(await Self.waitForReads(reader, 1))
        await reader.releaseOne()
        await refresher.drain()
        #expect(await feed.store.latest?.id == "e3")

        await refresher.frameArrived(Self.request(4))
        #expect(await Self.waitForReads(reader, 1))
        await reader.releaseOne()
        await refresher.drain()
        #expect(await feed.store.latest == nil)
        if case .unavailable(let why)? = await refresher.lastRead?.outcome {
            #expect(why == .notResponding)
        } else {
            Issue.record("expected an unavailable read")
        }
    }

    /// The first frame of a task: planning waits for the table being read
    /// instead of planning without one.
    @Test func theFirstFramesTableIsWaitedForWhileItIsRead() async throws {
        let reader = GatedReader()
        let clock = ManualClock()
        let feed = ElementFeed(clock: clock)
        let refresher = ElementRefresher(reader: reader, feed: feed)
        await refresher.frameArrived(Self.request(1))
        let planning = Task { await feed.waitFor(seq: 1, width: 1000, height: 800, timeout: 0.2) }
        #expect(await clock.waitForSleepers(1))
        #expect(await Self.waitForReads(reader, 1))
        await reader.releaseOne()
        #expect(await planning.value?.id == "e1")
        #expect(clock.now() == 0)
        await refresher.drain()
    }

    @Test func planningDoesNotWaitForASlowRead() async throws {
        let reader = GatedReader()
        let clock = ManualClock()
        let feed = ElementFeed(clock: clock)
        let refresher = ElementRefresher(reader: reader, feed: feed)
        await refresher.frameArrived(Self.request(3))
        #expect(await Self.waitForReads(reader, 1))
        await reader.releaseOne()
        await refresher.drain()

        // Frame 7's read hangs; planning waits at most its timeout, then uses table e3.
        await refresher.frameArrived(Self.request(7))
        #expect(await Self.waitForReads(reader, 1))
        let planning = Task { await feed.waitFor(seq: 7, width: 1000, height: 800, timeout: 0.5) }
        #expect(await clock.waitForSleepers(1))
        clock.advance(by: 0.5)
        let table = await planning.value
        #expect(table?.id == "e3")
        await reader.releaseOne()
        await refresher.drain()
    }
}

@Suite struct AXWorkerRefusalTests {
    static let mapping = WalkFixtures.mapping

    @Test func withoutAccessibilityPermissionNothingIsRead() async throws {
        let worker = AXWorker(trusted: { false })
        let other = try #require(ProcessLookup.target(pid: 1))
        let read = await worker.read(ElementReadRequest(frameSeq: 1, mapping: Self.mapping, target: other))
        guard case .unavailable(.noPermission) = read.outcome else {
            Issue.record("expected no_permission, got \(read.outcome)")
            return
        }
        #expect(read.visited == 0)
    }

    @Test func ownProcessIsNeverRead() async throws {
        let worker = AXWorker(trusted: { true })
        let me = try #require(ProcessLookup.target(pid: getpid()))
        let read = await worker.read(ElementReadRequest(frameSeq: 1, mapping: Self.mapping, target: me))
        guard case .unavailable(.ownProcess) = read.outcome else {
            Issue.record("expected own_process, got \(read.outcome)")
            return
        }
    }

    @Test func appsOnTheNeverLookListAreNeverRead() async throws {
        let worker = AXWorker(trusted: { true }, isAlive: { _ in true })
        let vault = TargetProcess(pid: 1, startedAt: Date(), bundleID: "com.example.vault")
        let read = await worker.read(
            ElementReadRequest(frameSeq: 1, mapping: Self.mapping, target: vault, neverRead: ["com.example.vault"]))
        guard case .unavailable(.neverRead) = read.outcome else {
            Issue.record("expected never_read, got \(read.outcome)")
            return
        }
        #expect(read.visited == 0)
    }

    @Test func aTargetThatExitedOrWhosePidWasReusedIsNotRead() async throws {
        let worker = AXWorker(trusted: { true })
        let launchd = try #require(ProcessLookup.target(pid: 1))
        let impostor = TargetProcess(pid: 1, startedAt: launchd.startedAt.addingTimeInterval(-5), bundleID: nil)
        let read = await worker.read(ElementReadRequest(frameSeq: 1, mapping: Self.mapping, target: impostor))
        guard case .unavailable(.targetGone) = read.outcome else {
            Issue.record("expected target_gone, got \(read.outcome)")
            return
        }
    }

    @Test func unknownTablesAndNumbersAreReportedAsUnknown() async {
        let worker = AXWorker(trusted: { true })
        guard case .unknown = await worker.recheck(table: "e1", n: 1) else {
            Issue.record("expected unknown")
            return
        }
        #expect(await worker.entry(table: "e9", n: 2) == nil)
    }
}
