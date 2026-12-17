import AppCore
import CoreGraphics
import Foundation
import Testing

@testable import MacBridge

/// What counts as the user taking over, decided without any real input.
@Suite struct TakeoverWatchTests {
    let island = CGRect(x: 600, y: 0, width: 470, height: 32)
    let target: pid_t = 4242
    let other: pid_t = 777

    func watch(_ state: TaskState = .working, _ mode: RunMode = .takeover, tolerance: PointerTolerance = .standard)
        -> TakeoverWatch
    {
        var w = TakeoverWatch(tolerance: tolerance, shortcuts: [SystemShortcuts.fallbackTalk, Shortcut.defaultOpenBox])
        w.islandAreas = [island]
        w.setTask(.init(state: state, mode: mode, target: target))
        return w
    }

    func move(_ x: Double, _ y: Double, at t: Double) -> ObservedInput { ObservedInput(kind: .mouseMove, time: t, x: x, y: y) }
    func click(_ x: Double, _ y: Double, at t: Double) -> ObservedInput { ObservedInput(kind: .mouseDown, time: t, x: x, y: y) }

    @Test func mouseOnTheIslandNeverCountsInAnyState() {
        for state in TaskState.allCases {
            var w = watch(state)
            let outcomes = [
                move(700, 10, at: 1.00), move(710, 12, at: 1.01), move(720, 14, at: 1.02), move(730, 16, at: 1.03),
                click(800, 16, at: 1.1), ObservedInput(kind: .mouseUp, time: 1.2, x: 800, y: 16),
                ObservedInput(kind: .scroll, time: 1.3, x: 800, y: 16),
            ].map { w.observe($0, desktop: .none) }
            #expect(outcomes.allSatisfy { $0 == .none }, "state \(state)")
        }
    }

    @Test func movingTowardTheIslandFromOutsideStillTakesOver() {
        var w = watch()
        // Three moves within 0.25 s below the island, the last one on it.
        #expect(w.observe(move(700, 300, at: 1.00), desktop: .none) == .none)
        #expect(w.observe(move(700, 200, at: 1.05), desktop: .none) == .none)
        #expect(w.observe(move(700, 100, at: 1.10), desktop: .none) == .takeover)
        #expect(w.observe(move(700, 10, at: 1.12), desktop: .none) == .none)
    }

    @Test func ownShortcutsNeverCountButOtherKeysDo() {
        let ctrl: UInt64 = 0x0004_0000, shift: UInt64 = 0x0002_0000
        var w = watch()
        let chord: [ObservedInput] = [
            ObservedInput(kind: .flagsChanged, time: 1.0, flags: ctrl),
            ObservedInput(kind: .flagsChanged, time: 1.02, flags: ctrl | shift),
            ObservedInput(kind: .keyDown, keyCode: 49, time: 1.05, flags: ctrl | shift),
            ObservedInput(kind: .keyUp, keyCode: 49, time: 1.5),
            ObservedInput(kind: .flagsChanged, time: 1.55, flags: 0),
        ]
        #expect(chord.map { w.observe($0, desktop: .none) }.allSatisfy { $0 == .none })
        // ⌃C right after is the user typing.
        #expect(w.observe(ObservedInput(kind: .flagsChanged, time: 2, flags: ctrl), desktop: .none) == .none)
        #expect(w.observe(ObservedInput(kind: .keyDown, keyCode: 8, time: 2.1, flags: ctrl), desktop: .none) == .takeover)
    }

    @Test func onlyStartingAndWorkingCount() {
        for state in TaskState.allCases {
            var w = watch(state)
            let o = w.observe(ObservedInput(kind: .keyDown, keyCode: 0, time: 1), desktop: .none)
            #expect(o == (state == .starting || state == .working ? .takeover : .none), "state \(state)")
        }
    }

    @Test func escTwiceStopsEverythingInEveryStateAndMode() {
        for mode in [RunMode.takeover, .background, .dryRun, .guide] {
            for state in TaskState.allCases {
                var w = watch(state, mode)
                _ = w.observe(ObservedInput(kind: .keyDown, keyCode: 53, time: 1.0), desktop: .none)
                let second = w.observe(ObservedInput(kind: .keyDown, keyCode: 53, time: 1.9), desktop: .none)
                #expect(second == .stopAll, "\(mode) \(state)")
            }
        }
        // More than a second apart: no stop.
        var w = watch(.paused)
        _ = w.observe(ObservedInput(kind: .keyDown, keyCode: 53, time: 1.0), desktop: .none)
        #expect(w.observe(ObservedInput(kind: .keyDown, keyCode: 53, time: 2.2), desktop: .none) == .none)
    }

    @Test func backgroundModeCountsOnlyInputIntoTheTargetApp() {
        let targetInFront = TakeoverWatch.Desktop(
            frontmost: { 4242 }, ownerAt: { p in p.x < 500 ? 4242 : 777 }, ownPanelHasKeyboard: { false })
        let otherInFront = TakeoverWatch.Desktop(
            frontmost: { 777 }, ownerAt: { p in p.x < 500 ? 4242 : 777 }, ownPanelHasKeyboard: { false })
        var w = watch(.working, .background)
        // The user types and clicks in another app: the task goes on.
        #expect(w.observe(ObservedInput(kind: .keyDown, keyCode: 0, time: 1), desktop: otherInFront) == .none)
        #expect(w.observe(click(900, 300, at: 1.1), desktop: otherInFront) == .none)
        // Pointer motion never counts in background mode, even over the target.
        for i in 0..<6 { #expect(w.observe(move(100 + Double(i), 300, at: 1.2 + 0.01 * Double(i)), desktop: targetInFront) == .none) }
        // A click on the target's window, or typing into it, pauses.
        #expect(w.observe(click(100, 300, at: 2), desktop: otherInFront) == .takeover)
        #expect(w.observe(ObservedInput(kind: .keyDown, keyCode: 0, time: 3), desktop: targetInFront) == .takeover)
    }

    @Test func typingIntoTheCommandBoxIsNotATakeover() {
        let panel = TakeoverWatch.Desktop(frontmost: { 4242 }, ownerAt: { _ in nil }, ownPanelHasKeyboard: { true })
        var w = watch()
        #expect(w.observe(ObservedInput(kind: .keyDown, keyCode: 0, time: 1), desktop: panel) == .none)
        // Esc twice still stops from there.
        _ = w.observe(ObservedInput(kind: .keyDown, keyCode: 53, time: 2), desktop: panel)
        #expect(w.observe(ObservedInput(kind: .keyDown, keyCode: 53, time: 2.3), desktop: panel) == .stopAll)
    }

    @Test func ourTaggedEventsNeverCount() {
        var w = watch()
        for kind in [ObservedInput.Kind.keyDown, .mouseDown, .scroll, .mouseDrag, .flagsChanged] {
            let e = ObservedInput(kind: kind, keyCode: kind == .keyDown ? 53 : nil, userData: InputEventTag.userData, time: 1, x: 5, y: 500, flags: 0x40000)
            #expect(w.observe(e, desktop: .none) == .none)
        }
    }

    @Test(arguments: PointerTolerance.allCases)
    func sensitivityDecidesHowMuchMotionCounts(tolerance: PointerTolerance) {
        var w = watch(tolerance: tolerance)
        // Two small moves within 0.1 s.
        let a = w.observe(move(100, 300, at: 1.00), desktop: .none)
        let b = w.observe(move(101, 300, at: 1.05), desktop: .none)
        #expect(a == .none)
        #expect(b == (tolerance == .sensitive ? .takeover : .none))
        // A click always counts.
        #expect(w.observe(click(300, 300, at: 2), desktop: .none) == .takeover)
        // Assistive devices: jitter in place never counts, a real move does.
        var j = watch(tolerance: tolerance)
        let jitter = (0..<5).map { j.observe(move(100 + Double($0 % 2) * 3, 300, at: 3 + 0.05 * Double($0)), desktop: .none) }
        #expect(jitter.contains(.takeover) == (tolerance != .assistive))
        var m = watch(tolerance: tolerance)
        let moves = (0..<3).map { m.observe(move(100 + 40 * Double($0), 300, at: 4 + 0.1 * Double($0)), desktop: .none) }
        #expect(moves.last == .takeover)
    }

    @Test func backgroundModeKeepsTheStandardSensitivity() {
        var w = watch(.working, .background, tolerance: .assistive)
        #expect(w.arbiter.minTravel == 0)
        w.setTask(.init(state: .working, mode: .takeover, target: target))
        #expect(w.arbiter.minTravel == 48)
    }
}
