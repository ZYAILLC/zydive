import AppCore
import Foundation
import TestSupport
import Testing

@testable import AgentHost

/// Quitting the app while agy runs leaves no process behind, and two
/// requests at the same moment start one agy, not two.
@Suite(.serialized) struct AgyQuitAndSlotTests {
    /// Runs `body` on a thread of its own (it blocks, as the app's quit does).
    static func onThread<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { c in
            Thread.detachNewThread { c.resume(returning: body()) }
        }
    }

    static func start(_ host: AgyHost, _ home: FakeAgyHome, _ task: String) async -> Result<AgyRun, AgyFailure> {
        do throws(AgyFailure) {
            return .success(try await host.start(agy: home.agy, task: task))
        } catch {
            return .failure(error)
        }
    }

    static func children(_ home: FakeAgyHome) -> [pid_t] {
        (home.records("children").first?["pids"] as? [Int] ?? []).map { pid_t($0) }
    }

    @Test func quittingEndsAnAgyThatIgnoresSIGINTAndSIGTERMAndEverythingItStarted() async throws {
        let rig = MCPRig()
        let home = try FakeAgyHome()
        defer { home.remove() }
        // agy ignores SIGINT and SIGTERM; one child left its process group.
        try home.scenario(["mode": "hang"])
        let host = AgyHost(options: home.options(rig: rig), access: rig.host)
        let slot = AgyRunSlot()
        let begun = await slot.begin("wait") { task in await Self.start(host, home, task) }
        guard case .started(let run) = begun else {
            Issue.record("the run did not start")
            return
        }
        #expect(await realTimeUntil { !home.records("children").isEmpty })
        let family = Self.children(home) + [run.pid]
        #expect(family.count == 4)
        #expect(family.allSatisfy(isRunning))

        // The app's quit: blocks its thread, at most the quit limit.
        let started = Date()
        let left = await Self.onThread { slot.endForQuit(grace: 0.3, limit: 3) }
        #expect(Date().timeIntervalSince(started) < 4.5)
        #expect(left.isEmpty)
        #expect(await stillRunning(family, seconds: 2).isEmpty, "nothing of the run outlives the app")
        #expect(ProcessTree.snapshot().filter { $0.pgid == run.pid && !$0.zombie }.isEmpty)
        let report = await run.finalReport()
        #expect(report.outcome == AgyOutcome.stopped)
        // Once quitting, nothing starts any more.
        let after = await slot.begin("again") { _ in .failure(.notInstalled) }
        if case .closed = after {} else { Issue.record("a run started after quitting") }
        await rig.finish()
    }

    @Test func whenTheRunDoesNotEndInTimeTheQuitKillsWhatIsLeft() async throws {
        let rig = MCPRig()
        let home = try FakeAgyHome()
        defer { home.remove() }
        try home.scenario(["mode": "hang"])
        let host = AgyHost(options: home.options(rig: rig), access: rig.host)
        let run = try await host.start(agy: home.agy, task: "wait")
        #expect(await realTimeUntil { !home.records("children").isEmpty })
        let family = Self.children(home) + [run.pid]
        // A limit far shorter than SIGINT and SIGTERM take: the quit itself
        // sends SIGKILL to the recorded family.
        let left = await Self.onThread { run.endForQuit(grace: 5, limit: 0.2) }
        #expect(left.isEmpty)
        #expect(await stillRunning(family, seconds: 2).isEmpty)
        _ = await run.finalReport()
        await rig.finish()
    }

    @Test func twoRequestsAtTheSameMomentStartOneAgy() async throws {
        let rig = MCPRig()
        let home = try FakeAgyHome()
        defer { home.remove() }
        try home.scenario(["mode": "hang"])
        let host = AgyHost(options: home.options(rig: rig), access: rig.host)
        let slot = AgyRunSlot()
        let starts = Locked(0)
        let start: @Sendable (String) async -> Result<AgyRun, AgyFailure> = { task in
            starts.withLock { $0 += 1 }
            // As long as `agy login --status` may take.
            try? await Task.sleep(for: .milliseconds(150))
            return await Self.start(host, home, task)
        }
        async let a = slot.begin("first", start: start)
        async let b = slot.begin("second", start: start)
        let results = await [a, b]
        let started = results.compactMap { if case .started(let r) = $0 { r } else { nil } }
        let joined = results.filter { if case .joined = $0 { true } else { false } }
        #expect(started.count == 1)
        #expect(joined.count == 1)
        #expect(starts.withLock { $0 } == 1)
        #expect(await slot.isBusy)
        // One agy process: one start record; the second request's words
        // went to it as more to do.
        #expect(await realTimeUntil { home.records("user").count == 2 })
        #expect(home.records("start").count == 1)
        // Whichever came first started the run; the other's words followed.
        #expect(Set(home.records("user").compactMap { $0["content"] as? String }) == ["first", "second"])
        // A third request while it runs joins too.
        let third = await slot.begin("third", start: start)
        if case .joined = third {} else { Issue.record("a second run started") }
        #expect(starts.withLock { $0 } == 1)

        let run = try #require(started.first)
        let family = Self.children(home) + [run.pid]
        await slot.stop()
        #expect(await !slot.isBusy)
        #expect(await stillRunning(family).isEmpty)
        await rig.finish()
    }

    @Test func aStopWhileStartingStopsTheRunAsSoonAsItExists() async throws {
        let rig = MCPRig()
        let home = try FakeAgyHome()
        defer { home.remove() }
        try home.scenario(["mode": "hang"])
        let host = AgyHost(options: home.options(rig: rig), access: rig.host)
        let slot = AgyRunSlot()
        let gate = Locked(false)
        async let begun = slot.begin("wait") { task in
            _ = await realTimeUntil { gate.withLock { $0 } }
            return await Self.start(host, home, task)
        }
        _ = await realTimeUntil(seconds: 0.05) { false }
        await slot.stop()
        gate.withLock { $0 = true }
        guard case .started(let run) = await begun else {
            Issue.record("the run did not start")
            return
        }
        #expect(await run.finalReport().outcome == AgyOutcome.stopped)
        #expect(await stillRunning([run.pid]).isEmpty)
        #expect(await !slot.isBusy)
        await rig.finish()
    }
}
