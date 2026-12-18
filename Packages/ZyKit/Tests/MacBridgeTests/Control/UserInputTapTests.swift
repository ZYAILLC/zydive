import AppCore
import CoreGraphics
import Foundation
import TestSupport
import Testing

@testable import MacBridge

/// The user-input tap on a fake event tap: synthetic CGEvents go through the
/// same code the real tap callback runs. Nothing is posted, no tap is created.
@Suite struct UserInputTapTests {
    let working = TakeoverWatch.TaskContext(state: .working, mode: .takeover, target: 4242)

    /// Every kind of event the input path posts, built by the real poster,
    /// is recognised as ours; the same events without the mark are the user's.
    @Test func ourOwnPostedEventsAreNeverATakeover() throws {
        let rig = TapRig()
        #expect(rig.tap.start())
        rig.tap.setTask(working)
        let poster = CGEventPoster(stop: InputStopSignal(), layout: KeyboardLayout(table: [:]), windows: { [] }, ownPID: 1)
        let planned: [OSEvent] = [
            OSEvent(.mouseMove, x: 300, y: 300), OSEvent(.mouseDown, x: 300, y: 300), OSEvent(.mouseUp, x: 300, y: 300),
            OSEvent(.mouseMove, x: 310, y: 300), OSEvent(.mouseMove, x: 320, y: 300), OSEvent(.mouseMove, x: 330, y: 300),
            OSEvent(.mouseDown, x: 300, y: 300, button: "right"), OSEvent(.mouseUp, x: 300, y: 300, button: "right"),
            OSEvent(.mouseDown, x: 10, y: 10), OSEvent(.mouseDrag, x: 50, y: 50), OSEvent(.mouseUp, x: 50, y: 50),
            OSEvent(.scroll, x: 300, y: 300, dy: -3),
            OSEvent(.keyDown, key: "shift"), OSEvent(.keyDown, key: "a", flags: 0x20000), OSEvent(.keyUp, key: "a"),
            OSEvent(.keyUp, key: "shift"), OSEvent(.keyDown, key: "escape"), OSEvent(.keyUp, key: "escape"),
            OSEvent(.keyDown, key: "escape"), OSEvent(.unicode, text: "你好 hello"),
        ]
        var events: [CGEvent] = []
        for p in planned { events += try poster.events(for: p, to: .system) }
        #expect(events.count > planned.count)  // the text is a down and an up
        for e in events { rig.send(e.type, e, after: 0.01) }
        #expect(rig.log.takeovers.isEmpty)
        #expect(!rig.stop.isStopped && !rig.relay.isTriggered)
        #expect(rig.log.escapes == 0)  // our Esc presses are not the user's

        // Control: the same click without the mark is the user's and takes over at once.
        let user = SyntheticEvents.mouse(.leftMouseDown, x: 300, y: 300)
        rig.send(user.type, user)
        #expect(rig.log.takeovers.count == 1 && rig.stop.isStopped)
    }

    @Test func aTakeoverSetsTheStopFlagBeforeAnyoneIsTold() {
        let stop = InputStopSignal()
        let seen = Counter()
        let relay = StopRelay(input: stop, release: {})
        let tap = UserInputTap(
            clock: ManualClock(), input: stop, relay: relay, taps: FakeEventTaps(), desktop: .none,
            handlers: .init(onTakeover: { _ in if stop.isStopped { seen.add() } }))
        tap.setTask(working)
        #expect(tap.handle(ObservedInput(kind: .scroll, time: 1, x: 5, y: 5)) == .takeover)
        #expect(seen.value == 1)
    }

    /// Continue after a takeover waits until the user kept still: the tap
    /// tells how long since their last input; moves on the island (to reach
    /// Continue) do not count.
    @Test func theTapTellsHowLongTheUserHasBeenStill() {
        let stop = InputStopSignal()
        let clock = ManualClock()
        let tap = UserInputTap(
            clock: clock, input: stop, relay: StopRelay(input: stop, release: {}), taps: FakeEventTaps(), desktop: .none)
        #expect(tap.idleSeconds == .infinity)
        tap.setTask(.init(state: .paused, mode: .takeover))
        tap.setIslandAreas([CGRect(x: 500, y: 0, width: 300, height: 80)])
        clock.advance(by: 10)
        tap.handle(ObservedInput(kind: .mouseMove, time: 10, x: 100, y: 300))
        clock.advance(by: 1)
        #expect(tap.idleSeconds == 1)
        tap.handle(ObservedInput(kind: .mouseMove, time: 11, x: 600, y: 40))
        clock.advance(by: 0.5)
        #expect(tap.idleSeconds == 1.5, "moving on the island is not input that resets the wait")
    }

    @Test func escTwiceRunsTheStopRelayOnce() {
        let rig = TapRig()
        rig.tap.start()
        rig.tap.setTask(.init(state: .paused, mode: .takeover))
        rig.send(.keyDown, SyntheticEvents.key(53, down: true))
        rig.send(.keyUp, SyntheticEvents.key(53, down: false))
        #expect(!rig.relay.isTriggered)
        rig.send(.keyDown, SyntheticEvents.key(53, down: true), after: 0.3)
        #expect(rig.relay.isTriggered && rig.relay.cause == .doubleEscape)
        #expect(rig.stop.isStopped && rig.releases.value == 1)
        #expect(rig.log.escapes == 2)
        // A third and fourth Esc do not run the relay again.
        rig.send(.keyDown, SyntheticEvents.key(53, down: true), after: 0.1)
        rig.send(.keyDown, SyntheticEvents.key(53, down: true), after: 0.1)
        #expect(rig.releases.value == 1)
        // The next task: stopping works again.
        rig.relay.reset()
        rig.tap.resetStop()
        #expect(!rig.stop.isStopped)
        rig.send(.keyDown, SyntheticEvents.key(53, down: true), after: 2)
        rig.send(.keyDown, SyntheticEvents.key(53, down: true), after: 0.2)
        #expect(rig.releases.value == 2)
    }

    /// Esc twice in task 1; task 2 starts (input allowed); the user takes
    /// over (input stopped by the takeover); Esc twice still stops everything.
    @Test func escTwiceAfterATakeoverInTheNextTaskStillStops() {
        let rig = TapRig()
        rig.tap.start()
        rig.tap.setTask(.init(state: .paused, mode: .takeover, target: 4242))
        rig.send(.keyDown, SyntheticEvents.key(53, down: true))
        rig.send(.keyDown, SyntheticEvents.key(53, down: true), after: 0.2)
        #expect(rig.releases.value == 1)
        // Task 2: the engine allows input again; the relay is not reset.
        rig.stop.reset()
        rig.tap.resetStop()
        rig.tap.setTask(working)
        let click = SyntheticEvents.mouse(.leftMouseDown, x: 300, y: 300)
        rig.send(click.type, click, after: 2)
        #expect(rig.log.takeovers.count == 1 && rig.stop.isStopped)
        rig.tap.setTask(.init(state: .paused, mode: .takeover, target: 4242))
        rig.send(.keyDown, SyntheticEvents.key(53, down: true), after: 2)
        rig.send(.keyDown, SyntheticEvents.key(53, down: true), after: 0.2)
        #expect(rig.releases.value == 2)
        #expect(rig.relay.isTriggered && rig.relay.cause == .doubleEscape)
    }

    @Test func islandMouseThroughTheTapIsNotATakeover() {
        let rig = TapRig()
        rig.tap.start()
        rig.tap.setTask(working)
        rig.tap.setIslandAreas([CGRect(x: 600, y: 0, width: 470, height: 32)])
        for x in stride(from: 650.0, to: 700, by: 10) { rig.send(.mouseMoved, SyntheticEvents.mouse(.mouseMoved, x: x, y: 10), after: 0.01) }
        rig.send(.leftMouseDown, SyntheticEvents.mouse(.leftMouseDown, x: 700, y: 10))
        rig.send(.leftMouseUp, SyntheticEvents.mouse(.leftMouseUp, x: 700, y: 10))
        #expect(rig.log.takeovers.isEmpty && !rig.stop.isStopped)
        rig.send(.leftMouseDown, SyntheticEvents.mouse(.leftMouseDown, x: 700, y: 300))
        #expect(rig.log.takeovers.count == 1)
    }

    @Test func aTapTheSystemDisablesIsEnabledAgain() {
        let rig = TapRig()
        rig.tap.start()
        rig.taps.disable(by: .tapDisabledByTimeout)
        rig.taps.disable(by: .tapDisabledByUserInput)
        #expect(rig.taps.handle.isEnabled)
        #expect(rig.tap.reenableCount == 2)
        #expect(rig.tap.health == .running && rig.tap.takeoverAllowed)
        // Disabled without a notice: the next tick notices.
        rig.taps.handle.systemDisabled()
        rig.tap.tick()
        #expect(rig.taps.handle.isEnabled && rig.tap.reenableCount == 3)
    }

    @Test func aTapThatCannotBeEnabledAgainForbidsAndPausesTakeover() {
        let rig = TapRig(taps: FakeEventTaps(canReenable: false))
        rig.tap.start()
        rig.tap.setTask(working)
        rig.taps.disable()
        #expect(rig.tap.health == .failed(.cannotReenable))
        #expect(!rig.tap.takeoverAllowed)
        // Nobody could stop a takeover-mode task from the keyboard now: paused.
        #expect(rig.stop.isStopped)
        #expect(rig.log.takeovers.count == 1 && rig.log.takeovers[0] == nil)
        #expect(rig.log.health == [.running, .failed(.cannotReenable)])
        // Reported once.
        rig.tap.tick()
        #expect(rig.log.health.count == 2)
    }

    @Test func aRefusedTapForbidsTakeoverMode() {
        let rig = TapRig(taps: FakeEventTaps(refuse: true))
        #expect(!rig.tap.start())
        #expect(rig.tap.health == .failed(.cannotCreate))
        #expect(!rig.tap.takeoverAllowed)
        #expect(rig.log.health == [.failed(.cannotCreate)])
    }

    @Test func stopRemovesTheTap() {
        let rig = TapRig()
        rig.tap.start()
        rig.tap.stop()
        #expect(rig.taps.handle.invalidated)
        #expect(rig.tap.health == .off && !rig.tap.takeoverAllowed)
    }

    @Test func aModifierHeldAloneIsDecidedOnTheNextTick() {
        let rig = TapRig()
        rig.tap.start()
        rig.tap.setTask(working)
        rig.tap.setOwnShortcuts([SystemShortcuts.fallbackTalk])
        rig.send(.flagsChanged, SyntheticEvents.flags(0x0004_0000))  // ⌃ could start ⌃⇧Space
        rig.tap.tick()
        #expect(rig.log.takeovers.isEmpty)
        rig.clock.advance(by: OwnShortcutFilter.pendingLimit + 0.01)
        rig.tap.tick()
        #expect(rig.log.takeovers.count == 1 && rig.stop.isStopped)
    }

    @Test func reducesEventsToWhatTheDetectionNeeds() throws {
        let key = SyntheticEvents.key(53, down: true, flags: 0x0004_0000 | 0x2000 | 0x1)  // control plus side bits
        let k = try #require(UserInputTap.observe(.keyDown, key, time: 3))
        #expect(k.kind == .keyDown && k.keyCode == 53 && k.flags == 0x0004_0000 && k.x == nil && k.time == 3)
        let f = try #require(UserInputTap.observe(.flagsChanged, SyntheticEvents.flags(0x0010_0000 | 0x8), time: 1))
        #expect(f.kind == .flagsChanged && f.flags == 0x0010_0000 && f.keyCode == nil)
        let m = try #require(UserInputTap.observe(.otherMouseDragged, SyntheticEvents.mouse(.leftMouseDragged, x: 12, y: 34), time: 2))
        #expect(m.kind == .mouseDrag && m.x == 12 && m.y == 34 && m.flags == nil)
        #expect(UserInputTap.observe(.rightMouseUp, SyntheticEvents.mouse(.rightMouseUp, x: 1, y: 1), time: 0)?.kind == .mouseUp)
        #expect(UserInputTap.observe(.tapDisabledByTimeout, key, time: 0) == nil)
        // The tap listens to every kind it reduces.
        for t: CGEventType in [.keyDown, .keyUp, .flagsChanged, .rightMouseUp, .otherMouseUp, .otherMouseDragged, .scrollWheel] {
            #expect(UserInputTap.mask & (CGEventMask(1) << t.rawValue) != 0)
        }
    }
}
