import CoreGraphics
import Foundation
import TestSupport
import Testing

@testable import AppCore
@testable import MacBridge

/// Keys and the mouse button are let go after being held 10 s, on the
/// manual clock (no real waiting).
@Suite struct HoldWatchdogTests {
    let pid = TakeoverRig.pid

    @Test func aHeldKeyIsLetGoAtTenSecondsInTheTargetProcess() async {
        let rig = TakeoverRig()
        rig.wired.watchdog.start()
        defer { rig.wired.watchdog.stop() }
        _ = await rig.clock.waitForSleepers(1)
        #expect(await rig.run(.hold(key: "shift")).ok)
        await rig.advance(by: 9.875)
        #expect(!rig.events.contains { $0.kind == .keyUp })
        await rig.advance(by: 0.125)
        #expect(rig.events.last?.kind == .keyUp && rig.events.last?.key == "shift")
        #expect(rig.log.last?.target == .process(pid))
        #expect(rig.autoReleased == [["shift"]])
    }

    @Test func aHeldButtonIsLetGoAtTenSecondsWhereItWentDown() async {
        let rig = TakeoverRig()
        rig.wired.watchdog.start()
        defer { rig.wired.watchdog.stop() }
        _ = await rig.clock.waitForSleepers(1)
        #expect(await rig.run(.move(x: 100, y: 100)).ok)
        #expect(await rig.run(.holdMouse(.left)).ok)
        #expect(await rig.run(.move(x: 500, y: 400)).ok)
        await rig.advance(by: 10)
        let up = rig.events.last
        #expect(up?.kind == .mouseUp && up?.x == 100.5 && up?.y == 100.5)
        #expect(rig.autoReleased == [["mouse_left"]])
        // Later commands start from nothing held.
        #expect(await rig.run(.click(x: 20, y: 20, button: .left, count: 1)).ok)
        #expect(rig.events.last?.flags == 0)
    }

    @Test func aHoldLetGoInTimeIsNotTouchedAndANewHoldGetsItsOwnTenSeconds() async {
        let rig = TakeoverRig()
        rig.wired.watchdog.start()
        defer { rig.wired.watchdog.stop() }
        _ = await rig.clock.waitForSleepers(1)
        #expect(await rig.run(.hold(key: "option")).ok)
        await rig.advance(by: 6)
        #expect(await rig.run(.release(key: "option")).ok)
        await rig.advance(by: 2)
        #expect(await rig.run(.hold(key: "cmd")).ok)
        let count = rig.poster.count
        await rig.advance(by: 9.5)
        #expect(rig.poster.count == count && rig.autoReleased.isEmpty)
        await rig.advance(by: 0.5)
        #expect(rig.autoReleased == [["cmd"]])
    }

    @Test func aHoldFromBackgroundModeIsLetGoWithinTenSecondsToo() async {
        let rig = TakeoverRig()
        #expect(await rig.run(.hold(key: "shift"), mode: .background).ok)
        rig.wired.watchdog.start()
        defer { rig.wired.watchdog.stop() }
        _ = await rig.clock.waitForSleepers(1)
        await rig.advance(by: 9.5)
        #expect(rig.autoReleased.isEmpty)
        await rig.advance(by: 0.5)
        #expect(rig.autoReleased == [["shift"]])
        #expect(rig.log.last?.event.kind == .keyUp && rig.log.last?.target == .process(pid))
    }

    @Test func aStaleHoldIsLetGoBeforeTheNextLineEvenWithoutTheWatchdog() async {
        let rig = TakeoverRig()
        #expect(await rig.run(.hold(key: "shift")).ok)
        rig.clock.advance(by: 11)
        #expect(await rig.run(.click(x: 20, y: 20, button: .left, count: 1)).ok)
        let kinds = rig.events.map(\.kind)
        #expect(kinds == [.keyDown, .keyUp, .mouseMove, .mouseDown, .mouseUp])
        // The click no longer carries shift.
        #expect(rig.events.last?.flags == 0)
    }

    @Test func stoppingTheWatchdogEndsItsLoop() async {
        let rig = TakeoverRig()
        rig.wired.watchdog.start()
        #expect(await rig.clock.waitForSleepers(1))
        #expect(rig.wired.watchdog.isRunning)
        rig.wired.watchdog.stop()
        #expect(!rig.wired.watchdog.isRunning)
        #expect(await rig.clock.waitForSleepers(0))
        for _ in 0..<1000 where rig.clock.sleeperCount > 0 { await Task.yield() }
        #expect(rig.clock.sleeperCount == 0)
    }
}
