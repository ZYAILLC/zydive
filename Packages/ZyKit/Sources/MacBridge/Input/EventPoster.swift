// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import AppKit
import CoreGraphics
import Foundation
import Synchronization

/// Where OS events go.
public enum PostTarget: Hashable, Sendable {
    /// The HID event stream (takeover): moves the real pointer.
    case system
    /// One process (background): the real pointer and focus do not move.
    case process(pid_t)
}

public enum PostError: Error, Equatable, Sendable {
    case createFailed(String)
    /// Events are never sent to this app's own process (it would hang).
    case ownProcess
    /// The stop flag was set; nothing but releases goes out.
    case stopped
    /// A pointer event for a process that has no on-screen window to take it.
    case noWindow

    public var detail: String {
        switch self {
        case .createFailed(let kind): "could not create a \(kind) event"
        case .ownProcess: "input is never sent to this app's own process"
        case .stopped: "stopped"
        case .noWindow: "the target app has no window on screen to take the event"
        }
    }
}

/// Sends planned OS events. Implementations refuse this app's own process
/// and, while the stop flag is set, everything except releases.
public protocol EventPosting: AnyObject, Sendable {
    func post(_ e: OSEvent, to target: PostTarget) throws(PostError)
}

extension OSEvent {
    /// Letting go of a key or button: allowed even after a stop.
    public var isRelease: Bool { kind == .keyUp || kind == .mouseUp }
    public var isKey: Bool { kind == .keyDown || kind == .keyUp || kind == .unicode }
}

/// Records events instead of posting them (tests). Applies the same refusals
/// as the real poster so tests see what would have gone out.
public final class RecordingPoster: EventPosting {
    public struct Entry: Equatable, Sendable {
        public let event: OSEvent
        public let target: PostTarget
    }

    private let entries = Mutex<[Entry]>([])
    private let stop: InputStopSignal?
    private let ownPID: pid_t
    /// Called after each recorded event (tests use it to stop midway).
    private let after: (@Sendable (Int) -> Void)?

    public init(stop: InputStopSignal? = nil, ownPID: pid_t = getpid(), after: (@Sendable (Int) -> Void)? = nil) {
        self.stop = stop
        self.ownPID = ownPID
        self.after = after
    }

    public var log: [Entry] { entries.withLock { $0 } }
    public var count: Int { entries.withLock { $0.count } }

    public func post(_ e: OSEvent, to target: PostTarget) throws(PostError) {
        if case .process(let pid) = target, pid == ownPID { throw .ownProcess }
        if stop?.isStopped == true, !e.isRelease { throw .stopped }
        let n = entries.withLock {
            $0.append(Entry(event: e, target: target))
            return $0.count
        }
        after?(n)
    }
}

/// Builds CGEvents tagged with `InputEventTag` and posts them.
///
/// Pointer events for a process carry the target window's number and the
/// point in that window's coordinates: the window server does no hit test
/// for events sent to one process, and without them AppKit drops the event
/// (its window is 0). `NSEvent.mouseEvent` is the only public way to set the
/// window-relative location, so pointer events for a process start from it.
public final class CGEventPoster: EventPosting {
    private struct State {
        var lastPoint: [PostTarget: CGPoint] = [:]
        var downStrokes: [String: KeyStroke] = [:]
    }

    private let state = Mutex(State())
    private let stop: InputStopSignal
    private let layout: KeyboardLayout
    private let windows: @Sendable () -> [WindowInfo]
    private let ownPID: pid_t

    public init(
        stop: InputStopSignal, layout: KeyboardLayout = .shared,
        windows: @escaping @Sendable () -> [WindowInfo] = { WindowStack.onScreen() }, ownPID: pid_t = getpid()
    ) {
        self.stop = stop
        self.layout = layout
        self.windows = windows
        self.ownPID = ownPID
    }

    /// Whether this process may post events (Accessibility).
    public static var canPost: Bool { CGPreflightPostEventAccess() }

    public func post(_ e: OSEvent, to target: PostTarget) throws(PostError) {
        if case .process(let pid) = target, pid == ownPID { throw .ownProcess }
        if stop.isStopped, !e.isRelease { throw .stopped }
        for ev in try events(for: e, to: target) {
            switch target {
            case .system: ev.post(tap: .cghidEventTap)
            case .process(let pid): ev.postToPid(pid)
            }
        }
    }

    /// The tagged CGEvents for one planned event (a unicode chunk is a key
    /// down and a key up). Sleeps produce none; the caller waits.
    func events(for e: OSEvent, to target: PostTarget) throws(PostError) -> [CGEvent] {
        let source = CGEventSource(stateID: .privateState)
        source?.userData = InputEventTag.userData
        source?.localEventsSuppressionInterval = 0
        let point: CGPoint
        if let x = e.x, let y = e.y {
            point = CGPoint(x: x, y: y)
        } else {
            point = state.withLock { $0.lastPoint[target] } ?? CGEvent(source: nil)?.location ?? .zero
        }
        var out: [CGEvent] = []
        switch e.kind {
        case .sleep:
            return []
        case .mouseMove, .mouseDown, .mouseUp, .mouseDrag:
            let ev = try mouseEvent(e, at: point, source: source, target: target)
            out.append(ev)
            state.withLock { $0.lastPoint[target] = point }
        case .keyDown, .keyUp:
            let key = e.key ?? ""
            let remembered = state.withLock { $0.downStrokes[key] }
            guard let stroke = remembered ?? layout.resolve(key),
                let ev = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(stroke.code), keyDown: e.kind == .keyDown)
            else { throw .createFailed(e.kind.rawValue) }
            ev.flags = CGEventFlags(rawValue: e.flags | stroke.flags)
            out.append(ev)
            state.withLock { $0.downStrokes[key] = e.kind == .keyDown ? stroke : nil }
        case .unicode:
            // Characters go as Unicode strings, never as key codes, so an
            // active input method (Pinyin, Wubi, Kana) has nothing to compose.
            let units = Array((e.text ?? "").utf16)
            for down in [true, false] {
                guard let ev = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else {
                    throw .createFailed("unicode")
                }
                units.withUnsafeBufferPointer {
                    ev.keyboardSetUnicodeString(stringLength: units.count, unicodeString: $0.baseAddress)
                }
                ev.flags = CGEventFlags(rawValue: e.flags)
                out.append(ev)
            }
        case .scroll:
            out.append(try scrollEvent(e, at: point, source: source, target: target))
            state.withLock { $0.lastPoint[target] = point }
        }
        for ev in out { ev.setIntegerValueField(.eventSourceUserData, value: InputEventTag.userData) }
        return out
    }

    private static func cgTypes(_ button: String) -> (down: CGEventType, up: CGEventType, drag: CGEventType, cg: CGMouseButton) {
        switch button {
        case "right": (.rightMouseDown, .rightMouseUp, .rightMouseDragged, .right)
        case "middle": (.otherMouseDown, .otherMouseUp, .otherMouseDragged, .center)
        default: (.leftMouseDown, .leftMouseUp, .leftMouseDragged, .left)
        }
    }

    private static func nsTypes(_ button: String) -> (down: NSEvent.EventType, up: NSEvent.EventType, drag: NSEvent.EventType) {
        switch button {
        case "right": (.rightMouseDown, .rightMouseUp, .rightMouseDragged)
        case "middle": (.otherMouseDown, .otherMouseUp, .otherMouseDragged)
        default: (.leftMouseDown, .leftMouseUp, .leftMouseDragged)
        }
    }

    private func mouseEvent(_ e: OSEvent, at point: CGPoint, source: CGEventSource?, target: PostTarget) throws(PostError) -> CGEvent {
        let isPress = e.kind == .mouseDown || e.kind == .mouseUp
        let ev: CGEvent
        switch target {
        case .system:
            let t = Self.cgTypes(e.button)
            let type: CGEventType =
                switch e.kind {
                case .mouseDown: t.down
                case .mouseUp: t.up
                case .mouseDrag: t.drag
                default: .mouseMoved
                }
            guard let made = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: t.cg)
            else { throw .createFailed(e.kind.rawValue) }
            ev = made
        case .process(let pid):
            let t = Self.nsTypes(e.button)
            let type: NSEvent.EventType =
                switch e.kind {
                case .mouseDown: t.down
                case .mouseUp: t.up
                case .mouseDrag: t.drag
                default: .mouseMoved
                }
            guard let made = try windowEvent(type, at: point, pid: pid, clickCount: isPress ? e.clickState : 0, pressure: e.kind == .mouseUp ? 0 : 1)
            else { throw .createFailed(e.kind.rawValue) }
            ev = made
        }
        if isPress { ev.setIntegerValueField(.mouseEventClickState, value: Int64(e.clickState)) }
        if e.button == "middle" { ev.setIntegerValueField(.mouseEventButtonNumber, value: 2) }
        ev.flags = CGEventFlags(rawValue: e.flags)
        return ev
    }

    private func scrollEvent(_ e: OSEvent, at point: CGPoint, source: CGEventSource?, target: PostTarget) throws(PostError) -> CGEvent {
        let ev: CGEvent
        switch target {
        case .system:
            guard
                let made = CGEvent(
                    scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: Int32(e.dy), wheel2: Int32(e.dx),
                    wheel3: 0)
            else { throw .createFailed("scroll") }
            made.location = point
            ev = made
        case .process(let pid):
            // A pointer event carrying the window, turned into a scroll event.
            guard let made = try windowEvent(.mouseMoved, at: point, pid: pid, clickCount: 0, pressure: 0) else {
                throw .createFailed("scroll")
            }
            made.type = .scrollWheel
            made.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: Int64(e.dy))
            made.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: Int64(e.dx))
            made.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Double(e.dy))
            made.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: Double(e.dx))
            made.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(e.dy * 10))
            made.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(e.dx * 10))
            ev = made
        }
        ev.flags = CGEventFlags(rawValue: e.flags)
        return ev
    }

    /// A pointer event addressed to the target's window under `point`
    /// (global points), else to its frontmost normal window.
    ///
    /// `NSEvent.mouseEvent` stores the location it is given as window
    /// coordinates flipped by the main display's height, and AppKit in the
    /// receiving app reads it back as top-left window coordinates. So the
    /// location passed is the point relative to the window's top-left
    /// corner, flipped by the main display height.
    private func windowEvent(_ type: NSEvent.EventType, at point: CGPoint, pid: pid_t, clickCount: Int, pressure: Float) throws(PostError)
        -> CGEvent?
    {
        let list = windows()
        guard let window = WindowStack.placement(of: pid, at: point, in: list) ?? WindowStack.anyWindow(of: pid, in: list) else {
            throw .noWindow
        }
        let mainHeight = CGDisplayBounds(CGMainDisplayID()).height
        let local = NSPoint(x: point.x - window.bounds.minX, y: mainHeight - (point.y - window.bounds.minY))
        return NSEvent.mouseEvent(
            with: type, location: local, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: Int(window.id), context: nil, eventNumber: 0, clickCount: clickCount, pressure: pressure)?.cgEvent
    }
}
