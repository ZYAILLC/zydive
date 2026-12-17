// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// The stale-frame check: a command planned on a frame older than `staleMs`
/// is dropped when the screen changed near its target since.
public struct FrameHistory: Sendable {
    public struct Entry: Equatable, Sendable {
        public var seq: UInt32
        /// `SessionClock` seconds when the frame was captured.
        public var capturedAt: Double
        /// What changed since the previous frame: nil when unknown, an empty
        /// rectangle when nothing changed (a heartbeat frame).
        public var changed: PixelRect?
    }

    public var staleMs: Double
    public var capacity: Int
    public private(set) var entries: [Entry] = []

    public init(staleMs: Double = 1500, capacity: Int = 64) {
        self.staleMs = staleMs
        self.capacity = max(1, capacity)
    }

    public mutating func record(seq: UInt32, capturedAt: Double, changed: PixelRect?) {
        entries.append(Entry(seq: seq, capturedAt: capturedAt, changed: changed))
        if entries.count > capacity { entries.removeFirst(entries.count - capacity) }
    }

    public mutating func record(_ frame: Frame) {
        record(seq: frame.seq, capturedAt: frame.capturedAt, changed: frame.changed)
    }

    public var latest: Entry? { entries.last }

    /// True when a command written against frame `seq` should be dropped:
    /// the frame is older than `staleMs` and a later frame changed. With a
    /// `point` (frame pixels) only changes within `radius` of it count; an
    /// unknown change always counts. An unknown `seq` is never stale.
    public func isStale(seq: UInt32?, now: Double, point: (x: Int, y: Int)? = nil, radius: Int = 48) -> Bool {
        guard let seq, let base = entries.first(where: { $0.seq == seq }) else { return false }
        guard (now - base.capturedAt) * 1000 > staleMs else { return false }
        let later = entries.filter { $0.seq > seq }
        guard !later.isEmpty else { return false }
        guard let p = point else { return true }
        for e in later {
            guard let r = e.changed else { return true }  // unknown region: assume it changed
            if r.isEmpty { continue }  // heartbeat: nothing changed since the previous frame
            let hit = p.x + radius >= r.x && p.x - radius <= r.maxX && p.y + radius >= r.y && p.y - radius <= r.maxY
            if hit { return true }
        }
        return false
    }

    public func isStale(seq: UInt32?, clock: any SessionClock, point: (x: Int, y: Int)? = nil, radius: Int = 48)
        -> Bool
    {
        isStale(seq: seq, now: clock.now(), point: point, radius: radius)
    }
}
