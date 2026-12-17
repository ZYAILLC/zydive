// Portions derived from Freefall (MIT). See NOTICE.
import Foundation
import TestSupport
import Testing

@testable import AppCore

@Suite struct KillSwitchTests {
    @Test func escapeTwiceWithinOneSecond() {
        var k = KillSwitch()
        let first = k.onEscape(at: 1.0), second = k.onEscape(at: 1.8)
        #expect(!first && second)
        #expect(k.stopped)
        var slow = KillSwitch()
        let a = slow.onEscape(at: 1.0), b = slow.onEscape(at: 2.5)
        #expect(!a && !b)
        #expect(!slow.stopped)
    }

    @Test func readsTheSessionClock() {
        let clock = ManualClock(start: 10)
        var k = KillSwitch()
        let first = k.onEscape(clock: clock)
        clock.advance(by: 1.2)
        let late = k.onEscape(clock: clock)  // 1.2 s apart: starts a new pair
        clock.advance(by: 0.9)
        let second = k.onEscape(clock: clock)
        #expect(!first && !late && second)
        k.reset()
        #expect(!k.stopped)
    }
}

@Suite struct InputArbiterTests {
    func run(_ a: inout InputArbiter, _ events: [(ObservedInput, Bool)]) -> [InputArbiter.Decision] {
        events.map { a.observe($0.0, agentBusy: $0.1) }
    }

    @Test func ownTaggedEventsAreIgnored() {
        var a = InputArbiter()
        let d = run(&a, [(ObservedInput(kind: .mouseDown, userData: InputEventTag.userData, time: 1), true)])
        #expect(d == [.ignore])
        #expect(a.lastUserInput == nil)
        // An untagged event or another app's tag is the user's.
        let d1 = a.observe(ObservedInput(kind: .mouseDown, userData: 42, time: 2), agentBusy: true)
        #expect(d1 == .interrupt)
    }

    @Test func userInputInterruptsOnlyWhenBusy() {
        var a = InputArbiter()
        let d = run(&a, [
            (ObservedInput(kind: .keyDown, keyCode: 0, time: 1), false),
            (ObservedInput(kind: .keyDown, keyCode: 0, time: 2), true),
            (ObservedInput(kind: .mouseDown, time: 3), true),
            (ObservedInput(kind: .scroll, time: 4), true),
            (ObservedInput(kind: .keyUp, keyCode: 0, time: 5), true),
        ])
        #expect(d == [.ignore, .interrupt, .interrupt, .interrupt, .ignore])
        #expect(a.idleFor(now: 6) == 1)
        let clock = ManualClock(start: 7.5)
        #expect(a.idleFor(clock: clock) == 2.5)
    }

    // Karabiner-Elements posts untagged flagsChanged events repeating the
    // current modifier state when the frontmost app changes.
    @Test func flagsChangedWithoutAStateChangeDoesNotInterrupt() {
        let shift: UInt64 = 0x20000
        var a = InputArbiter()
        let d = run(&a, [
            (ObservedInput(kind: .flagsChanged, time: 1, flags: 0), true),
            (ObservedInput(kind: .flagsChanged, time: 1.1, flags: 0), true),
            (ObservedInput(kind: .flagsChanged, time: 2, flags: shift), false),
            (ObservedInput(kind: .flagsChanged, time: 3, flags: shift), true),
        ])
        #expect(d == [.ignore, .ignore, .ignore, .ignore])
        let d2 = a.observe(ObservedInput(kind: .keyDown, keyCode: 0, time: 4), agentBusy: true)
        #expect(d2 == .interrupt)
    }

    @Test func realModifierPressOrReleaseTakesOver() {
        let shift: UInt64 = 0x20000, command: UInt64 = 0x100000
        var a = InputArbiter()
        let d = run(&a, [
            (ObservedInput(kind: .flagsChanged, time: 1, flags: shift), true),
            (ObservedInput(kind: .flagsChanged, time: 2, flags: shift | command), true),
            (ObservedInput(kind: .flagsChanged, time: 3, flags: shift), true),
            (ObservedInput(kind: .flagsChanged, time: 4, flags: 0), true),
        ])
        #expect(d == [.interrupt, .interrupt, .interrupt, .interrupt])
    }

    @Test func ownTaggedModifierEventsDoNotMoveTheKnownState() {
        let command: UInt64 = 0x100000
        var a = InputArbiter()
        let d3 = a.observe(ObservedInput(kind: .flagsChanged, userData: InputEventTag.userData, time: 1, flags: command),
                          agentBusy: true)
        #expect(d3 == .ignore)
        #expect(a.lastFlags == 0)
        let d4 = a.observe(ObservedInput(kind: .flagsChanged, time: 2, flags: 0), agentBusy: true)
        #expect(d4 == .ignore)
        let d5 = a.observe(ObservedInput(kind: .flagsChanged, time: 3, flags: command), agentBusy: true)
        #expect(d5 == .interrupt)
    }

    @Test func smallMouseJitterDoesNotInterrupt() {
        var a = InputArbiter()
        let d = run(&a, [
            (ObservedInput(kind: .mouseMove, time: 1.0), true),
            (ObservedInput(kind: .mouseMove, time: 1.5), true),
            (ObservedInput(kind: .mouseMove, time: 1.55), true),
            (ObservedInput(kind: .mouseMove, time: 1.6), true),
        ])
        #expect(d == [.ignore, .ignore, .ignore, .interrupt])
    }

    @Test func escapeTwiceKillsEvenWhenIdle() {
        var a = InputArbiter()
        let esc = Keys.escapeKeyCode
        let d = run(&a, [
            (ObservedInput(kind: .keyDown, keyCode: esc, time: 1.0), false),
            (ObservedInput(kind: .keyDown, keyCode: esc, time: 1.4), false),
        ])
        #expect(d == [.ignore, .killAll])
    }

    func drift(_ a: inout InputArbiter, events n: Int, span: Double, travel: Double) -> InputArbiter.Decision {
        var last = InputArbiter.Decision.ignore
        for i in 0..<n {
            let k = n > 1 ? Double(i) / Double(n - 1) : 0
            last = a.observe(ObservedInput(kind: .mouseMove, time: 10 + span * k, x: 500 + travel * k, y: 300), agentBusy: true)
        }
        return last
    }

    @Test func pointerTolerances() {
        var a = InputArbiter(tolerance: .standard)
        #expect(drift(&a, events: 2, span: 0.2, travel: 500) == .ignore)
        a = InputArbiter(tolerance: .standard)
        #expect(drift(&a, events: 3, span: 0.24, travel: 0) == .interrupt)
        a = InputArbiter(tolerance: .standard)
        #expect(drift(&a, events: 3, span: 0.26, travel: 100) == .ignore)
        a = InputArbiter(tolerance: .sensitive)
        #expect(drift(&a, events: 2, span: 0.2, travel: 0) == .interrupt)
        a = InputArbiter(tolerance: .assistive)
        #expect(drift(&a, events: 20, span: 0.45, travel: 47.9) == .ignore)
        a = InputArbiter(tolerance: .assistive)
        #expect(drift(&a, events: 20, span: 0.45, travel: 48.1) == .interrupt)
        // Only motion changes: clicks, keys, scrolls and drags stop with every tolerance.
        for t in PointerTolerance.allCases {
            var b = InputArbiter(tolerance: t)
            let d6 = b.observe(.init(kind: .mouseDown, time: 1), agentBusy: true)
        #expect(d6 == .interrupt)
            let d7 = b.observe(.init(kind: .mouseDrag, time: 2), agentBusy: true)
        #expect(d7 == .interrupt)
        }
        #expect(PointerTolerance.assistive.effective(for: .background) == .standard)
        #expect(PointerTolerance.assistive.effective(for: .takeover) == .assistive)
    }
}

@Suite struct FrameHistoryTests {
    @Test func staleTargets() {
        var h = FrameHistory(staleMs: 1500)
        h.record(seq: 1, capturedAt: 0.0, changed: nil)
        h.record(seq: 2, capturedAt: 1.0, changed: PixelRect(x: 0, y: 0, width: 100, height: 100))
        #expect(!h.isStale(seq: 1, now: 1.0))  // young: never stale
        #expect(h.isStale(seq: 1, now: 2.0))  // old, and the screen changed since
        #expect(!h.isStale(seq: 1, now: 2.0, point: (900, 700)))  // the change is far from the target
        #expect(h.isStale(seq: 1, now: 2.0, point: (120, 120)))  // within 48 px of the change
        #expect(!h.isStale(seq: 1, now: 2.0, point: (149, 149), radius: 48))  // just outside
        #expect(h.isStale(seq: 1, now: 2.0, point: (148, 148), radius: 48))  // just inside
        #expect(!h.isStale(seq: 2, now: 9.0))  // the newest frame
        #expect(!h.isStale(seq: 99, now: 9.0))  // unknown seq: keep
        #expect(!h.isStale(seq: nil, now: 9.0))
    }

    @Test func heartbeatsNeverMakeACommandStale() {
        var h = FrameHistory(staleMs: 1500)
        h.record(seq: 1, capturedAt: 0.0, changed: PixelRect(x: 0, y: 0, width: 872, height: 576))
        h.record(seq: 2, capturedAt: 1.0, changed: PixelRect(x: 0, y: 0, width: 0, height: 0))  // nothing changed
        h.record(seq: 3, capturedAt: 2.0, changed: PixelRect(x: 0, y: 0, width: 0, height: 0))
        #expect(!h.isStale(seq: 1, now: 3.0, point: (100, 100)))
        h.record(seq: 4, capturedAt: 2.5, changed: nil)  // unknown region still counts
        #expect(h.isStale(seq: 1, now: 3.0, point: (100, 100)))
    }

    @Test func usesTheSessionClockWithoutWaiting() {
        let clock = ManualClock()
        var h = FrameHistory()
        h.record(seq: 7, capturedAt: clock.now(), changed: nil)
        clock.advance(by: 0.5)
        h.record(seq: 8, capturedAt: clock.now(), changed: PixelRect(x: 10, y: 10, width: 5, height: 5))
        #expect(!h.isStale(seq: 7, clock: clock, point: (12, 12)))
        clock.advance(by: 1.1)  // 1.6 s after frame 7
        #expect(h.isStale(seq: 7, clock: clock, point: (12, 12)))
    }

    @Test func historyIsBounded() {
        var h = FrameHistory(capacity: 3)
        for s in UInt32(1)...5 { h.record(seq: s, capturedAt: Double(s), changed: nil) }
        #expect(h.entries.map(\.seq) == [3, 4, 5])
        #expect(h.latest?.seq == 5)
        #expect(!h.isStale(seq: 1, now: 100))  // forgotten: kept as fresh
    }
}
