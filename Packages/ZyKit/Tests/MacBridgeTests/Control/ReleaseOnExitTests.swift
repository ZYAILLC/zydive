import AppCore
import Foundation
import Synchronization
import TestSupport
import Testing

@testable import MacBridge

/// Letting go of held keys when the process ends, and after a crash on the
/// next launch. Recording posters only: nothing reaches the system.
@Suite(.serialized) struct CrashReleaseTests {
    /// SIGUSR2 stands in for SIGINT/SIGTERM/SIGHUP: same code path, and the
    /// test runner itself never uses it. The process is not ended: the test
    /// passes a recording `terminate`.
    @Test func aSignalLetsGoFirstThenEndsTheProcessTheWayTheSenderMeant() async throws {
        let order = Mutex<[String]>([])
        let crash = CrashRelease(
            signals: [SIGUSR2], release: { order.withLock { $0.append("release") } },
            terminate: { sig in order.withLock { $0.append("terminate \(sig)") } })
        crash.install(atExit: false)
        defer { crash.uninstall() }
        raise(SIGUSR2)
        for _ in 0..<200 where order.withLock({ $0.count }) < 2 { try await Task.sleep(nanoseconds: 5_000_000) }
        #expect(order.withLock { $0 } == ["release", "terminate \(SIGUSR2)"])
    }

    @Test func theDefaultSignalsAreInterruptTerminateAndHangUp() {
        #expect(CrashRelease.defaultSignals == [SIGINT, SIGTERM, SIGHUP])
    }

    @Test func anAsyncReleaseFinishesBeforeTheProcessGoesOn() async {
        let (backend, poster) = InputTesting.backend()
        // Hold shift in the target, as a `hold shift` line would.
        let held = await InputTesting.run(backend, .hold(key: "shift"))
        #expect(held.ok)
        let release = CrashRelease.blocking(timeout: 2) { await backend.releaseAll() }
        release()
        #expect(poster.log.map(\.event.kind) == [.keyDown, .keyUp])
        #expect(poster.log.last?.event.key == "shift")
    }

    @Test func theExitHookRunsEveryReleaseOnce() {
        let n = Mutex(0)
        ExitHook.add { n.withLock { $0 += 1 } }
        ExitHook.runAll()
        ExitHook.runAll()
        #expect(n.withLock { $0 } == 1)
    }
}

@Suite struct StrayModifiersTests {
    let shift: UInt64 = 0x0002_0000, ctrl: UInt64 = 0x0004_0000, cmd: UInt64 = 0x0010_0000

    @Test func aModifierIsStrayWhenNoKeyboardHoldsIt() {
        #expect(StrayModifiers.stray(combined: cmd | shift | 0x100, hardware: shift | 0x100) == ["cmd"])
        #expect(StrayModifiers.stray(combined: shift, hardware: shift).isEmpty)  // the user is holding it
        #expect(StrayModifiers.stray(combined: 0x100, hardware: 0x100).isEmpty)
    }

    @Test func letsGoOfRecordedKeysThenStrayModifiers() {
        let events = StrayModifiers.releaseEvents(stray: ["shift", "cmd"], recorded: ["cmd", "a", "a", "return", "shift"])
        #expect(events.map(\.kind).allSatisfy { $0 == .keyUp })
        #expect(events.map(\.key) == ["a", "return", "cmd", "shift"])
        // Each modifier's key-up carries what is still down after it; the last carries nothing.
        #expect(events[0].flags == shift | cmd)
        #expect(events[2].flags == shift)
        #expect(events[3].flags == 0)
        // A recorded modifier that is not stray is not let go: the user may hold it.
        let held = StrayModifiers.releaseEvents(stray: [], recorded: ["option"])
        #expect(held.isEmpty)
    }

    @Test func atLaunchStrayKeysAreLetGoAndTheRecordCleared() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "stray-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let record = HeldKeysRecord(url: dir.appending(path: "held-keys.json"))
        record.write(["cmd", "k", "not-a-key"])
        #expect(record.read() == ["cmd", "k"])
        let poster = RecordingPoster()
        let released = StrayModifiers.release(flags: { (combined: self.cmd, hardware: 0) }, record: record, poster: poster)
        #expect(released == ["k", "cmd"])
        #expect(poster.log.allSatisfy { $0.target == .system && $0.event.kind == .keyUp })
        #expect(!FileManager.default.fileExists(atPath: record.url.path))
        // Nothing stray, nothing recorded: nothing is sent.
        let quiet = RecordingPoster()
        #expect(StrayModifiers.release(flags: { (combined: self.shift, hardware: self.shift) }, record: record, poster: quiet).isEmpty)
        #expect(quiet.count == 0)
    }

    @Test func releasesGoOutEvenAfterAStop() {
        let stop = InputStopSignal()
        stop.stop()
        let poster = RecordingPoster(stop: stop)
        StrayModifiers.release(flags: { (combined: self.ctrl, hardware: 0) }, record: nil, poster: poster)
        #expect(poster.log.map(\.event.key) == ["control"])
    }

    /// The input backend keeps the record up to date: the keys it holds
    /// while it holds them, nothing once everything is let go.
    @Test func theBackendWritesTheKeysItHolds() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "stray-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let record = HeldKeysRecord(url: dir.appending(path: "held-keys.json"))
        let (backend, _) = InputTesting.backend(heldRecord: record)
        #expect(await InputTesting.run(backend, .hold(key: "shift")).ok)
        #expect(record.read() == ["shift"])
        #expect(await InputTesting.run(backend, .press(keys: ["a"])).ok)
        #expect(record.read() == ["shift"])
        await backend.releaseAll()
        #expect(!FileManager.default.fileExists(atPath: record.url.path))
    }

    @Test func anEmptyWriteRemovesTheRecord() {
        let dir = FileManager.default.temporaryDirectory.appending(path: "stray-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let record = HeldKeysRecord(url: dir.appending(path: "held-keys.json"))
        record.write(["shift"])
        #expect(record.read() == ["shift"])
        record.write([])
        #expect(record.read().isEmpty)
    }
}

@Suite struct StopRelayTests {
    @Test func stopsInputFirstThenReleasesThenTheRestOnce() {
        let stop = InputStopSignal()
        let order = Mutex<[String]>([])
        let relay = StopRelay(
            input: stop, release: { order.withLock { $0.append(stop.isStopped ? "release after stop" : "release BEFORE stop") } },
            rest: { cause in order.withLock { $0.append("rest \(cause.rawValue)") } })
        #expect(relay.trigger(.stopButton))
        #expect(!relay.trigger(.doubleEscape))
        #expect(order.withLock { $0 } == ["release after stop", "rest stopButton"])
        #expect(relay.cause == .stopButton)
        // Input allowed again (a task started or continued): Esc twice
        // stops it again, all steps.
        stop.reset()
        #expect(relay.trigger(.doubleEscape))
        #expect(stop.isStopped && relay.cause == .doubleEscape)
        #expect(order.withLock { $0 }.count == 4)
        // While input stays stopped, a later trigger only re-asserts the flag.
        #expect(!relay.trigger(.stopButton))
        #expect(stop.isStopped && order.withLock { $0 }.count == 4)
        relay.reset()
        #expect(!stop.isStopped && !relay.isTriggered && relay.cause == nil)
    }

    /// A takeover stops input through the same flag. Esc twice after it, in
    /// a task that started after the last stop, must still stop everything.
    @Test func firesAgainAfterInputWasAllowedEvenWhenATakeoverStoppedIt() {
        let stop = InputStopSignal()
        let rests = Mutex<[StopCause]>([])
        let relay = StopRelay(input: stop, release: {}, rest: { c in rests.withLock { $0.append(c) } })
        #expect(relay.trigger(.doubleEscape))  // task 1
        stop.reset()  // task 2 starts: input allowed
        #expect(!relay.isTriggered)
        stop.stop()  // the user takes over
        #expect(relay.trigger(.doubleEscape))
        #expect(rests.withLock { $0 } == [.doubleEscape, .doubleEscape])
        #expect(relay.isTriggered && stop.isStopped)
        // Still the same epoch: no second run.
        #expect(!relay.trigger(.stopButton))
        #expect(rests.withLock { $0 }.count == 2)
    }

    @Test func everyResetStartsANewEpoch() {
        let stop = InputStopSignal()
        let first = stop.epoch
        stop.stop()
        #expect(stop.epoch == first)
        stop.reset()
        #expect(stop.epoch == first &+ 1 && !stop.isStopped)
    }
}

@Suite struct SecureInputWatchTests {
    @Test func reportsTheStateAndEveryChange() async {
        let clock = ManualClock()
        let on = Atomic<Bool>(false)
        let seen = Mutex<[Bool]>([])
        let watch = SecureInputWatch(clock: clock, interval: 0.25, read: { on.load(ordering: .relaxed) }) { v in
            seen.withLock { $0.append(v) }
        }
        let running = Task { await watch.run() }
        #expect(await clock.waitForSleepers(1))
        on.store(true, ordering: .relaxed)
        clock.advance(by: 0.25)
        #expect(await clock.waitForSleepers(1))
        clock.advance(by: 0.25)  // unchanged
        #expect(await clock.waitForSleepers(1))
        on.store(false, ordering: .relaxed)
        clock.advance(by: 0.25)
        #expect(await clock.waitForSleepers(1))
        running.cancel()
        await running.value
        #expect(seen.withLock { $0 } == [false, true, false])
    }
}
