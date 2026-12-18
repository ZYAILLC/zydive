// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import AppKit
import CoreGraphics
import Foundation
import Synchronization

/// Watches the user's mouse and keyboard with a listen-only event tap: it
/// never changes, delays or drops an event. Tells the task when the user
/// takes over and stops everything on Esc twice (see `TakeoverWatch` for the
/// rules).
///
/// - On a takeover the input stop flag is set right here, before anyone is
///   told, so no further event goes out; then `onTakeover` runs.
/// - On Esc twice `StopRelay` runs right here (stop flag, release, the rest).
/// - The system disables a tap that is too slow or while secure input
///   hides keys; it is enabled again at once (on the "disabled" notice and on
///   every `tick()`). When it cannot be created or enabled again, `health`
///   is `.failed`, takeover mode is not allowed, and a task in takeover mode
///   is paused, since nobody could stop it from the keyboard any more.
public final class UserInputTap: Sendable {
    public enum Health: Equatable, Sendable {
        case off, running
        case failed(Failure)
    }

    public enum Failure: String, Equatable, Sendable {
        /// The system refused the tap: no Accessibility or Input Monitoring permission.
        case cannotCreate
        /// The system disabled the tap and it could not be enabled again.
        case cannotReenable
    }

    public struct Handlers: Sendable {
        /// The user took over (the stop flag is already set). Nil input: the
        /// tap was lost while the task was in takeover mode.
        public var onTakeover: @Sendable (ObservedInput?) -> Void
        /// Every Esc the user presses (stops speech and clears drawings).
        public var onEscape: @Sendable () -> Void
        public var onHealth: @Sendable (Health) -> Void

        public init(
            onTakeover: @escaping @Sendable (ObservedInput?) -> Void = { _ in },
            onEscape: @escaping @Sendable () -> Void = {}, onHealth: @escaping @Sendable (Health) -> Void = { _ in }
        ) {
            self.onTakeover = onTakeover
            self.onEscape = onEscape
            self.onHealth = onHealth
        }
    }

    private struct State {
        var watch: TakeoverWatch
        var health = Health.off
        var tap: (any EventTapHandle)?
        var reenabled = 0
    }

    private let clock: any SessionClock
    private let input: InputStopSignal
    private let relay: StopRelay
    private let taps: any EventTapMaking
    private let desktop: TakeoverWatch.Desktop
    private let handlers: Handlers
    private let state: Mutex<State>
    private let timer = Mutex<(any DispatchSourceTimer)?>(nil)

    public init(
        clock: any SessionClock, input: InputStopSignal, relay: StopRelay, taps: any EventTapMaking = QuartzEventTaps(),
        desktop: TakeoverWatch.Desktop = .live, tolerance: PointerTolerance = .standard, handlers: Handlers = Handlers()
    ) {
        self.clock = clock
        self.input = input
        self.relay = relay
        self.taps = taps
        self.desktop = desktop
        self.handlers = handlers
        state = Mutex(State(watch: TakeoverWatch(tolerance: tolerance)))
    }

    /// The event types the tap listens to.
    public static let mask: CGEventMask = {
        let types: [CGEventType] = [
            .keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp,
            .rightMouseUp, .otherMouseUp, .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
            .scrollWheel,
        ]
        return types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
    }()

    /// The device-independent modifier bits: caps lock, shift, control,
    /// option, command and fn. Side (left/right) and coalescing bits are left
    /// out, so a remapper's virtual keyboard reporting the same modifiers
    /// counts as the same state.
    public static let modifierMask: UInt64 =
        CGEventFlags.maskAlphaShift.rawValue | CGEventFlags.maskShift.rawValue | CGEventFlags.maskControl.rawValue
        | CGEventFlags.maskAlternate.rawValue | CGEventFlags.maskCommand.rawValue | CGEventFlags.maskSecondaryFn.rawValue

    /// Reduces a CGEvent to what takeover detection needs. Pure.
    public static func observe(_ type: CGEventType, _ event: CGEvent, time: Double) -> ObservedInput? {
        let kind: ObservedInput.Kind
        switch type {
        case .keyDown: kind = .keyDown
        case .keyUp: kind = .keyUp
        case .flagsChanged: kind = .flagsChanged
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: kind = .mouseDown
        case .leftMouseUp, .rightMouseUp, .otherMouseUp: kind = .mouseUp
        case .mouseMoved: kind = .mouseMove
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged: kind = .mouseDrag
        case .scrollWheel: kind = .scroll
        default: return nil
        }
        let isKey = kind == .keyDown || kind == .keyUp || kind == .flagsChanged
        let code = isKey && kind != .flagsChanged ? UInt16(event.getIntegerValueField(.keyboardEventKeycode)) : nil
        let p = isKey ? nil : Optional(event.location)
        // Modifier state for flagsChanged (the arbiter's remapper check) and
        // key downs (which shortcut a key belongs to).
        let flags = kind == .flagsChanged || kind == .keyDown ? Optional(event.flags.rawValue & modifierMask) : nil
        return ObservedInput(
            kind: kind, keyCode: code, userData: event.getIntegerValueField(.eventSourceUserData), time: time,
            x: p.map { Double($0.x) }, y: p.map { Double($0.y) }, flags: flags)
    }

    // MARK: - Lifecycle

    /// Creates the tap. False (and `health == .failed(.cannotCreate)`) when
    /// the system refuses.
    @discardableResult
    public func start() -> Bool {
        if state.withLock({ $0.tap != nil }) { return true }
        let tap = taps.makeListenOnlyTap(mask: Self.mask) { [weak self] type, event in
            self?.process(type, event)
        }
        let health: Health = tap == nil ? .failed(.cannotCreate) : .running
        state.withLock {
            $0.tap = tap
            $0.health = health
        }
        handlers.onHealth(health)
        return tap != nil
    }

    /// Checks the tap every `interval` seconds (re-enables it, decides
    /// modifier presses held too long for a shortcut).
    public func startTicking(interval: Double = 0.2) {
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInteractive))
        t.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(20))
        t.setEventHandler { [weak self] in self?.tick() }
        timer.withLock {
            $0?.cancel()
            $0 = t
        }
        t.resume()
    }

    public func stop() {
        timer.withLock {
            $0?.cancel()
            $0 = nil
        }
        let tap = state.withLock { s -> (any EventTapHandle)? in
            defer {
                s.tap = nil
                s.health = .off
            }
            return s.tap
        }
        tap?.invalidate()
        if tap != nil { handlers.onHealth(.off) }
    }

    public var health: Health { state.withLock { $0.health } }

    /// Takeover mode needs a working tap: without it the user could not stop
    /// the task by moving the mouse or pressing a key.
    public var takeoverAllowed: Bool { health == .running }

    /// Seconds since the user's last own input outside the island
    /// (infinity before any).
    public var idleSeconds: Double { state.withLock { $0.watch.arbiter.idleFor(now: clock.now()) } }

    /// How often the tap was enabled again after the system disabled it.
    public var reenableCount: Int { state.withLock { $0.reenabled } }

    // MARK: - Configuration

    public func setTask(_ task: TakeoverWatch.TaskContext) { state.withLock { $0.watch.setTask(task) } }

    public func setTolerance(_ t: PointerTolerance) { state.withLock { $0.watch.setTolerance(t) } }

    /// The island's frames in Quartz global points.
    public func setIslandAreas(_ areas: [CGRect]) { state.withLock { $0.watch.islandAreas = areas } }

    public func setOwnShortcuts(_ shortcuts: Set<Shortcut>) { state.withLock { $0.watch.filter.shortcuts = shortcuts } }

    public func ownShortcutPressed(_ s: Shortcut) { state.withLock { $0.watch.filter.ownShortcutPressed(s) } }

    public func ownShortcutReleased(_ s: Shortcut) { state.withLock { $0.watch.filter.ownShortcutReleased(s) } }

    /// A new task starts: Esc twice may stop it again.
    public func resetStop() { state.withLock { $0.watch.resetStop() } }

    // MARK: - Events

    /// One event from the tap (also called by tests with synthetic events).
    public func process(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            reenable()
            return
        }
        guard let o = Self.observe(type, event, time: clock.now()) else { return }
        handle(o)
    }

    /// Runs one observed event through `TakeoverWatch` and acts on the outcome.
    @discardableResult
    public func handle(_ o: ObservedInput) -> TakeoverWatch.Outcome {
        let outcome = state.withLock { $0.watch.observe(o, desktop: desktop) }
        if o.kind == .keyDown, o.keyCode == Keys.escapeKeyCode, !o.isOurs { handlers.onEscape() }
        act(outcome, o)
        return outcome
    }

    /// Re-enables a tap the system disabled and decides modifier presses
    /// held too long for a shortcut.
    public func tick() {
        let tap = state.withLock { $0.tap }
        if let tap, !tap.isEnabled { reenable() }
        let outcome = state.withLock { $0.watch.expire(now: clock.now(), desktop: desktop) }
        act(outcome, nil)
    }

    private func act(_ outcome: TakeoverWatch.Outcome, _ o: ObservedInput?) {
        switch outcome {
        case .none:
            break
        case .takeover:
            input.stop()
            handlers.onTakeover(o)
        case .stopAll:
            relay.trigger(.doubleEscape)
        }
    }

    private func reenable() {
        guard let tap = state.withLock({ $0.tap }) else { return }
        tap.setEnabled(true)
        if tap.isEnabled {
            state.withLock { $0.reenabled += 1 }
            return
        }
        let (changed, busyTakeover) = state.withLock { s -> (Bool, Bool) in
            let changed = s.health != .failed(.cannotReenable)
            s.health = .failed(.cannotReenable)
            let t = s.watch.task
            return (changed, t.mode == .takeover && t.state.userInputMeansTakeover)
        }
        guard changed else { return }
        if busyTakeover {
            input.stop()
            handlers.onTakeover(nil)
        }
        handlers.onHealth(.failed(.cannotReenable))
    }
}

extension TakeoverWatch.Desktop {
    /// The real desktop: the frontmost app, the topmost window at a point.
    /// `ownPanelHasKeyboard` comes from the app (its command box).
    public static let live = live(ownPanelHasKeyboard: { false })

    public static func live(ownPanelHasKeyboard: @escaping @Sendable () -> Bool) -> Self {
        Self(
            frontmost: { FrontApp.pid() },
            ownerAt: { p in WindowStack.onScreen().first { $0.alpha > 0 && $0.bounds.contains(p) }?.ownerPID },
            ownPanelHasKeyboard: ownPanelHasKeyboard)
    }
}
