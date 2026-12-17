// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// What the listen-only event monitor saw, reduced to what the arbiter needs.
public struct ObservedInput: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case keyDown, keyUp, flagsChanged, mouseDown, mouseUp, mouseMove, mouseDrag, scroll
    }

    public var kind: Kind
    public var keyCode: UInt16?
    /// `kCGEventSourceUserData` of the event; this app tags its own events.
    public var userData: Int64
    /// `SessionClock` seconds.
    public var time: Double
    /// Pointer location (Quartz global points) for mouse events, when known.
    public var x: Double?
    public var y: Double?
    /// Modifier state after a `flagsChanged` event (device-independent
    /// modifier bits), when known.
    public var flags: UInt64?

    public init(
        kind: Kind, keyCode: UInt16? = nil, userData: Int64 = 0, time: Double, x: Double? = nil, y: Double? = nil,
        flags: UInt64? = nil
    ) {
        self.kind = kind
        self.keyCode = keyCode
        self.userData = userData
        self.time = time
        self.x = x
        self.y = y
        self.flags = flags
    }

    public var isOurs: Bool { InputEventTag.isOurs(userData) }
}

/// Decides what the user's own input means for a running task.
///
/// - Events this app posted (tagged) are ignored.
/// - Esc twice within 1 s: `.killAll`, in any state.
/// - Any other key, mouse button, scroll or drag while the agent is busy:
///   `.interrupt`.
/// - A `flagsChanged` event whose modifier state equals the last known one
///   changes nothing and is ignored: keyboard remappers such as
///   Karabiner-Elements post such events when the frontmost app changes. A
///   real modifier press or release changes the state and interrupts.
/// - Plain mouse motion interrupts only past `moveThreshold` events within
///   `moveWindow` seconds (3 within 0.25 s by default), so a bumped trackpad
///   does not stop a task, and, when `minTravel` is above 0, only once that
///   motion covers `minTravel` points in a straight line.
///
/// The engine decides when the agent counts as busy (only while starting or
/// working, see `TaskState.userInputMeansTakeover`).
public struct InputArbiter: Sendable {
    public enum Decision: Equatable, Sendable { case ignore, interrupt, killAll }

    public var killSwitch = KillSwitch()
    public var moveThreshold = 3
    public var moveWindow = 0.25
    /// Straight-line travel (points) from the oldest motion event in the
    /// window to the newest before motion counts; 0 means any distance.
    /// Without locations on the events the count alone decides.
    public var minTravel = 0.0
    private var moves: [(time: Double, x: Double?, y: Double?)] = []
    public private(set) var lastUserInput: Double?
    /// Modifier state from the last untagged `flagsChanged` event that
    /// carried one; nothing held at start.
    public private(set) var lastFlags: UInt64 = 0

    public init() {}

    public init(tolerance: PointerTolerance) {
        apply(tolerance)
    }

    /// Use the motion rule of `t`.
    public mutating func apply(_ t: PointerTolerance) {
        moveThreshold = t.moveThreshold
        moveWindow = t.moveWindow
        minTravel = t.minTravel
        moves.removeAll()
    }

    public mutating func observe(_ e: ObservedInput, agentBusy: Bool) -> Decision {
        if e.isOurs { return .ignore }
        if e.kind == .flagsChanged, let f = e.flags {
            let unchanged = f == lastFlags
            lastFlags = f
            if unchanged { return .ignore }
        }
        if e.kind == .keyDown, e.keyCode == Keys.escapeKeyCode {
            lastUserInput = e.time
            if killSwitch.onEscape(at: e.time) { return .killAll }
            return agentBusy ? .interrupt : .ignore
        }
        lastUserInput = e.time
        guard agentBusy else { return .ignore }
        switch e.kind {
        case .keyDown, .mouseDown, .scroll, .mouseDrag, .flagsChanged:
            return .interrupt
        case .mouseMove:
            moves = moves.filter { e.time - $0.time <= moveWindow } + [(e.time, e.x, e.y)]
            guard moves.count >= moveThreshold else { return .ignore }
            guard minTravel > 0, let a = moves.first, let ax = a.x, let ay = a.y, let bx = e.x, let by = e.y else {
                return .interrupt
            }
            return hypot(bx - ax, by - ay) >= minTravel ? .interrupt : .ignore
        case .keyUp, .mouseUp:
            return .ignore
        }
    }

    /// Seconds since the user's last own input (infinity if none yet).
    public func idleFor(now: Double) -> Double { lastUserInput.map { now - $0 } ?? .infinity }

    public func idleFor(clock: any SessionClock) -> Double { idleFor(now: clock.now()) }
}

/// How much pointer motion counts as "the user took control" (a setting).
/// Gamepad and assistive pointers (head pointers, joysticks, eye trackers)
/// drift and jitter by themselves, which `standard` can read as a takeover.
///
/// - `standard` (default): 3 motion events within 0.25 s, any distance.
/// - `sensitive`: 2 motion events within 0.25 s.
/// - `assistive`: 3 motion events within 0.5 s that also travel at least 48
///   points in a straight line, so drift and jitter in place never stop a
///   task while a deliberate move does.
///
/// Only motion changes: a click, key, scroll or drag by the user interrupts
/// with every tolerance, and Esc twice always stops everything. Takeover and
/// dry runs use the chosen tolerance; background mode keeps `standard`.
public enum PointerTolerance: String, Hashable, Sendable, Codable, CaseIterable {
    case sensitive, standard, assistive

    public var moveThreshold: Int { self == .sensitive ? 2 : 3 }
    public var moveWindow: Double { self == .assistive ? 0.5 : 0.25 }
    public var minTravel: Double { self == .assistive ? 48 : 0 }

    /// The tolerance takeover detection uses in `mode`.
    public func effective(for mode: RunMode) -> PointerTolerance {
        mode == .background ? .standard : self
    }
}
