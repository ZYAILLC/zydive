// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import CoreGraphics
import Foundation

/// State shared by the background and takeover paths: what is held down and
/// where, and the one loop every planned event goes out through.
///
/// Lives on the input queue (owned by `MacInputBackend`); never shared
/// across threads.
public final class InputSession {
    let poster: any EventPosting
    let stop: InputStopSignal
    let clock: any SessionClock
    /// Blocking sleep on the input queue, in seconds.
    let sleep: (Double) -> Void

    /// Keys and the mouse button held by earlier lines.
    public private(set) var held = HeldState()
    /// Where held keys and the button went (they are released there).
    public private(set) var heldTarget: PostTarget?
    /// Where the held button went down (global points).
    public private(set) var pressedAt: CGPoint?
    /// The last point a pointer event went to, per target.
    public private(set) var lastPoint: [PostTarget: CGPoint] = [:]
    /// Events actually posted (not planned), for tests and logs.
    public private(set) var postedCount = 0
    /// `SessionClock` time of the last posted event.
    public private(set) var lastPostedAt: Double?
    /// Hears the names of the keys held whenever they change (the held-keys
    /// record for the next launch).
    var onHeldKeys: (([String]) -> Void)?

    init(poster: any EventPosting, stop: InputStopSignal, clock: any SessionClock, sleep: @escaping (Double) -> Void) {
        self.poster = poster
        self.stop = stop
        self.clock = clock
        self.sleep = sleep
    }

    public enum Failure: Error, Equatable {
        case refusedChord(SystemChords.Refusal)
        /// Text while cmd or control is held would run shortcuts.
        case modifiedType
        case stopped
        case post(PostError)

        public var code: FailureCode {
            switch self {
            case .refusedChord, .modifiedType: .denied
            case .stopped: .cancelled
            case .post(.ownProcess): .unsupported
            case .post(.stopped): .cancelled
            case .post(.noWindow): .needsTakeover
            case .post(.createFailed): .eventFailed
            }
        }

        public var detail: String {
            switch self {
            case .refusedChord(let r): r.detail
            case .modifiedType: "text is not typed while cmd or control is held (it would run shortcuts)"
            case .stopped: "stopped"
            case .post(let e): e.detail
            }
        }
    }

    /// Posts `events` in order to `target`. Before every event: the stop
    /// flag (only releases pass once it is set), system chords given what
    /// is already held (`appOnly`: also the shortcuts that must stay in the
    /// target app), and text while cmd or control is held. Sleeps are slept
    /// in 10 ms slices with the same stop check. On any failure everything
    /// held is let go and nothing further is sent.
    public func postAll(_ events: [OSEvent], to target: PostTarget, appOnly: Bool) throws(Failure) {
        do throws(Failure) {
            for e in events {
                if e.kind == .sleep {
                    try sleepChecked(milliseconds: e.ms)
                    continue
                }
                if !e.isRelease, stop.isStopped { throw .stopped }
                if e.kind == .keyDown, let key = e.key, let why = SystemChords.refusal(held.keys + [key], appOnly: appOnly) {
                    throw .refusedChord(why)
                }
                if e.kind == .unicode, SystemChords.holdsShortcutModifier(held.keys) || e.flags & SystemChords.shortcutFlags != 0 {
                    throw .modifiedType
                }
                do {
                    try poster.post(e, to: target)
                } catch {
                    throw .post(error)
                }
                postedCount += 1
                lastPostedAt = clock.now()
                track(e, target: target)
            }
        } catch {
            releaseAll()
            throw error
        }
    }

    private func sleepChecked(milliseconds ms: Int) throws(Failure) {
        var left = Double(max(0, ms)) / 1000
        while left > 0 {
            if stop.isStopped { throw .stopped }
            let slice = min(left, 0.01)
            sleep(slice)
            left -= slice
        }
        if stop.isStopped { throw .stopped }
    }

    private func track(_ e: OSEvent, target: PostTarget) {
        let keysBefore = held.keys
        defer { if held.keys != keysBefore { onHeldKeys?(held.keys) } }
        let at = e.x.flatMap { x in e.y.map { CGPoint(x: x, y: $0) } }
        switch e.kind {
        case .keyDown:
            if let key = e.key, !held.keys.contains(key) { held.keys.append(key) }
        case .keyUp:
            held.keys.removeAll { $0 == e.key }
        case .mouseDown:
            held.button = e.button
            pressedAt = at ?? lastPoint[target]
        case .mouseUp:
            held.button = nil
            pressedAt = nil
        default:
            break
        }
        if let at { lastPoint[target] = at }
        heldTarget = held.isEmpty ? nil : target
    }

    /// Lets go of every held key and button where they went down. Allowed
    /// while stopped. Returns the names released.
    @discardableResult
    public func releaseAll() -> [String] {
        let names = held.names
        let hadKeys = !held.keys.isEmpty
        defer { if hadKeys { onHeldKeys?([]) } }
        // Nothing held, or nothing of it was ever posted anywhere.
        guard !names.isEmpty, let target = heldTarget else {
            held = HeldState()
            pressedAt = nil
            return []
        }
        let at = pressedAt.map { (x: Double($0.x), y: Double($0.y)) }
        var copy = held
        let events = (try? EventPlanner.releaseAll(&copy, at: at)) ?? []
        for e in events {
            // A drag back to where the button went down is skipped after a
            // stop (only releases pass); the button still goes up.
            try? poster.post(e, to: target)
        }
        held = HeldState()
        pressedAt = nil
        heldTarget = nil
        return names
    }
}
