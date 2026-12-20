// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// The element tables read for recent frames.
///
/// A new table is read after every new frame. The newest one is what the
/// next round is planned on; the last `capacity` (8) stay so a command
/// planned on a table a moment ago still resolves by its table id (and is
/// then re-checked against the live element before acting).
public struct ElementStore: Sendable {
    public static let defaultCapacity = 8

    public let capacity: Int
    /// Oldest first; the last one is `latest`.
    public private(set) var tables: [ElementTable] = []
    /// Tables and "unchanged" updates received since the store was made.
    public private(set) var received = 0

    public init(capacity: Int = defaultCapacity) {
        self.capacity = max(1, capacity)
    }

    /// The newest table.
    public var latest: ElementTable? { tables.last }

    /// A table read for a newer frame. A table with the same id replaces the older one.
    public mutating func put(_ table: ElementTable) {
        tables.removeAll { $0.id.unicodeScalars.elementsEqual(table.id.unicodeScalars) }
        tables.append(table)
        if tables.count > capacity { tables.removeFirst(tables.count - capacity) }
        received += 1
    }

    /// The newest table still holds for a newer frame of the same size: it
    /// is not read again, only its `frameSeq` moves on. Ignored (false)
    /// unless `tableID` names the newest table and the size matches.
    @discardableResult
    public mutating func markUnchanged(tableID: String, frameSeq: Int, width: Int, height: Int) -> Bool {
        guard let t = latest, t.id.unicodeScalars.elementsEqual(tableID.unicodeScalars), t.fits(width: width, height: height),
            ElementTableBuilder.int32(frameSeq) != nil
        else { return false }
        if frameSeq > Int(t.frameSeq) { tables[tables.count - 1] = t.advanced(to: UInt32(frameSeq)) }
        received += 1
        return true
    }

    /// A JSON-shaped update: a full table (see `ElementTableBuilder.parse`),
    /// or `unchanged: true` with the `table`, `frame_seq` and `frame` it
    /// still holds for. A malformed full table throws and changes nothing.
    public mutating func receive(_ payload: [String: Any]) throws(ElementTableError) {
        typealias Loose = ElementTableBuilder.Loose
        if Loose.isTrue(payload["unchanged"]) {
            guard let t = latest, let id = payload["table"] as? String, let seq = Loose.int(payload["frame_seq"]),
                let frame = payload["frame"] as? [Any], frame.count == 2, Loose.equals(frame[0], t.width),
                Loose.equals(frame[1], t.height)
            else { return }
            markUnchanged(tableID: id, frameSeq: seq, width: t.width, height: t.height)
            return
        }
        put(try ElementTableBuilder.parse(payload))
    }

    /// Forget every table (the target app changed, the task ended).
    public mutating func clear() {
        tables.removeAll()
    }

    /// The newest table, when it was read for a frame of this size.
    public func forFrame(width: Int, height: Int) -> ElementTable? {
        guard let t = latest, t.fits(width: width, height: height) else { return nil }
        return t
    }

    /// A recent table by its id.
    public func table(id: String) -> ElementTable? {
        tables.last { $0.id.unicodeScalars.elementsEqual(id.unicodeScalars) }
    }
}

/// An `ElementStore` that planning can wait on: the reader reads elements
/// right after it delivers a frame, so the table for a frame may arrive a
/// moment after the frame.
public actor ElementFeed {
    public private(set) var store: ElementStore
    private let clock: any SessionClock
    private var waiters: [UInt64: CheckedContinuation<Bool, Never>] = [:]
    private var timers: [UInt64: Task<Void, Never>] = [:]
    private var nextWaiter: UInt64 = 0

    public init(clock: any SessionClock, capacity: Int = ElementStore.defaultCapacity) {
        self.clock = clock
        self.store = ElementStore(capacity: capacity)
    }

    /// Reads the elements of a frame again, set by whoever owns the reader.
    private var rereader: (@Sendable (Frame) async -> Void)?

    public func setReread(_ read: @escaping @Sendable (Frame) async -> Void) {
        rereader = read
    }

    /// Reads the elements under `frame` again and returns when the table is
    /// in. A table is read when its frame arrives, and an app can be behind
    /// its own pixels then (Chrome lists the old page for a moment after a
    /// new one is drawn); the task loop asks again once the screen is quiet.
    public func reread(_ frame: Frame) async {
        await rereader?(frame)
    }

    public func put(_ table: ElementTable) {
        store.put(table)
        wakeAll()
    }

    @discardableResult
    public func markUnchanged(tableID: String, frameSeq: Int, width: Int, height: Int) -> Bool {
        let changed = store.markUnchanged(tableID: tableID, frameSeq: frameSeq, width: width, height: height)
        if changed { wakeAll() }
        return changed
    }

    /// No table may stand in for the current frames (the read failed); a
    /// read under way is no longer waited for.
    public func clear() {
        store.clear()
        reading = nil
    }

    /// A table is being read for frames up to this one (set by the reader
    /// when a read starts), so planning on such a frame waits for it even
    /// before the first table ever arrived.
    public private(set) var reading: UInt32?

    /// The reader started reading the table of frame `seq`.
    public func readStarted(seq: UInt32) {
        reading = max(reading ?? 0, seq)
    }

    /// The newest table for a frame of this size, waiting up to `timeout`
    /// seconds (on the session clock) for one read at or after frame `seq`
    /// when the newest is older. Returns at once when no table was ever
    /// received and none is being read (no reader, or no permission to
    /// read): the first frame of a task waits for the read under way. After
    /// the timeout the newest table of that size is returned even if it is
    /// older; nil when there is none.
    public func waitFor(seq: UInt32, width: Int, height: Int, timeout: Double) async -> ElementTable? {
        let end = clock.now() + timeout
        while true {
            if let t = store.latest, t.frameSeq >= seq { break }
            let left = end - clock.now()
            if left <= 0 || (store.received == 0 && reading == nil) || Task.isCancelled { break }
            if await !changed(within: left) { break }
        }
        return store.forFrame(width: width, height: height)
    }

    /// True when the store changed within `seconds`; false on timeout or cancellation.
    private func changed(within seconds: Double) async -> Bool {
        nextWaiter += 1
        let id = nextWaiter
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                waiters[id] = continuation
                let clock = self.clock
                timers[id] = Task { [weak self] in
                    do {
                        try await clock.sleep(seconds: seconds)
                    } catch {
                        return
                    }
                    await self?.finish(id, changed: false)
                }
            }
        } onCancel: {
            Task { await self.finish(id, changed: false) }
        }
    }

    private func finish(_ id: UInt64, changed: Bool) {
        timers.removeValue(forKey: id)?.cancel()
        waiters.removeValue(forKey: id)?.resume(returning: changed)
    }

    private func wakeAll() {
        for id in Array(waiters.keys) { finish(id, changed: true) }
    }
}
