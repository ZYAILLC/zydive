import AppCore
import CoreGraphics
import Foundation
import Synchronization
import TestSupport

@testable import MacBridge

/// An event tap that never touches the system: tests deliver events and
/// "disabled" notices by hand.
final class FakeEventTaps: EventTapMaking {
    private let refuse: Bool
    let handle: FakeTapHandle
    private let handler = Mutex<(@Sendable (CGEventType, CGEvent) -> Void)?>(nil)

    init(refuse: Bool = false, canReenable: Bool = true) {
        self.refuse = refuse
        handle = FakeTapHandle(canReenable: canReenable)
    }

    func makeListenOnlyTap(mask: CGEventMask, handler h: @escaping @Sendable (CGEventType, CGEvent) -> Void)
        -> (any EventTapHandle)?
    {
        if refuse { return nil }
        handler.withLock { $0 = h }
        return handle
    }

    /// What the system would do: send an event through the tap.
    func deliver(_ type: CGEventType, _ event: CGEvent) {
        handler.withLock { $0 }?(type, event)
    }

    /// The system turns the tap off and says so.
    func disable(by type: CGEventType = .tapDisabledByTimeout) {
        handle.systemDisabled()
        // The notice carries a null-ish event; any event will do here.
        deliver(type, CGEvent(source: nil)!)
    }
}

final class FakeTapHandle: EventTapHandle {
    private struct State {
        var enabled = true
        var canReenable: Bool
        var enableCalls = 0
        var invalidated = false
    }

    private let state: Mutex<State>

    init(canReenable: Bool) { state = Mutex(State(canReenable: canReenable)) }

    var isEnabled: Bool { state.withLock { $0.enabled } }
    var enableCalls: Int { state.withLock { $0.enableCalls } }
    var invalidated: Bool { state.withLock { $0.invalidated } }

    func systemDisabled() { state.withLock { $0.enabled = false } }

    func setCanReenable(_ on: Bool) { state.withLock { $0.canReenable = on } }

    func setEnabled(_ on: Bool) {
        state.withLock {
            $0.enableCalls += 1
            $0.enabled = on && $0.canReenable
        }
    }

    func invalidate() { state.withLock { $0.invalidated = true } }
}

/// Global shortcuts kept in memory; `fire` plays the hot key handler.
@MainActor
final class FakeHotKeys: HotKeyRegistering {
    var onEvent: ((UInt32, Bool) -> Void)?
    var registered: [UInt32: Shortcut] = [:]
    /// Shortcuts another app already holds.
    var taken: Set<Shortcut> = []
    var attempts: [Shortcut] = []

    func register(_ s: Shortcut, id: UInt32) -> HotKeyStatus {
        attempts.append(s)
        if taken.contains(s) { return .taken }
        registered[id] = s
        return .registered
    }

    func unregister(id: UInt32) { registered[id] = nil }

    func fire(_ s: Shortcut, pressed: Bool) {
        guard let id = registered.first(where: { $0.value == s })?.key else { return }
        onEvent?(id, pressed)
    }
}

/// Records what the user-input tap reports.
final class TapLog: Sendable {
    private let state = Mutex<(takeovers: [ObservedInput?], escapes: Int, health: [UserInputTap.Health])>(([], 0, []))

    var takeovers: [ObservedInput?] { state.withLock { $0.takeovers } }
    var escapes: Int { state.withLock { $0.escapes } }
    var health: [UserInputTap.Health] { state.withLock { $0.health } }

    var handlers: UserInputTap.Handlers {
        UserInputTap.Handlers(
            onTakeover: { o in self.state.withLock { $0.takeovers.append(o) } },
            onEscape: { self.state.withLock { $0.escapes += 1 } },
            onHealth: { h in self.state.withLock { $0.health.append(h) } })
    }
}

/// Synthetic CGEvents. Creating them posts nothing.
enum SyntheticEvents {
    static func key(_ code: UInt16, down: Bool, flags: UInt64 = 0, tagged: Bool = false) -> CGEvent {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
        e.flags = CGEventFlags(rawValue: flags)
        if tagged { e.setIntegerValueField(.eventSourceUserData, value: InputEventTag.userData) }
        return e
    }

    static func flags(_ flags: UInt64) -> CGEvent {
        let e = CGEvent(source: nil)!
        e.type = .flagsChanged
        e.flags = CGEventFlags(rawValue: flags)
        return e
    }

    static func mouse(_ type: CGEventType, x: Double, y: Double, tagged: Bool = false) -> CGEvent {
        let button: CGMouseButton = type == .rightMouseDown || type == .rightMouseUp ? .right : .left
        let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: button)!
        if tagged { e.setIntegerValueField(.eventSourceUserData, value: InputEventTag.userData) }
        return e
    }
}

/// A user-input tap on a fake event tap, with a stop relay that counts releases.
struct TapRig {
    let clock: ManualClock
    let stop = InputStopSignal()
    let relay: StopRelay
    let taps: FakeEventTaps
    let log = TapLog()
    let releases = Counter()
    let tap: UserInputTap

    init(
        clock: ManualClock = ManualClock(start: 100), taps: FakeEventTaps = FakeEventTaps(),
        desktop: TakeoverWatch.Desktop = .none, tolerance: PointerTolerance = .standard
    ) {
        self.clock = clock
        self.taps = taps
        let releases = releases
        relay = StopRelay(input: stop, release: { releases.add() })
        tap = UserInputTap(
            clock: clock, input: stop, relay: relay, taps: taps, desktop: desktop, tolerance: tolerance,
            handlers: log.handlers)
    }

    /// Sends a synthetic event through the fake tap, `dt` seconds after the previous one.
    func send(_ type: CGEventType, _ event: CGEvent, after dt: Double = 0.05) {
        clock.advance(by: dt)
        taps.deliver(type, event)
    }
}

final class Counter: Sendable {
    private let n = Mutex(0)
    func add() { n.withLock { $0 += 1 } }
    var value: Int { n.withLock { $0 } }
}
