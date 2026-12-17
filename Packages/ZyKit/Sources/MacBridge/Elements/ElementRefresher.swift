// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import Foundation

/// Reads a new element table after every frame and hands it to the
/// `ElementFeed` planning waits on.
///
/// One read at a time; while one runs, only the newest frame waits (older
/// ones are skipped, their table would be stale anyway). Planning never waits
/// on a read itself: it asks the feed, which gives up after its own timeout
/// and uses the newest table it has.
public actor ElementRefresher {
    private let reader: any ElementReading
    private let feed: ElementFeed
    private var running = false
    private var pending: ElementReadRequest?
    private var idle: [CheckedContinuation<Void, Never>] = []
    /// Seconds per read, newest last, at most `keepTimings`.
    public private(set) var timings: [Double] = []
    /// The most recent read.
    public private(set) var lastRead: ElementRead?
    /// Frames whose read was skipped because a newer frame arrived first.
    public private(set) var skipped = 0
    static let keepTimings = 200

    public init(reader: any ElementReading, feed: ElementFeed) {
        self.reader = reader
        self.feed = feed
    }

    /// A new frame arrived: read its table, or queue it behind the running
    /// read. The feed learns at once that a table for this frame is coming.
    public func frameArrived(_ request: ElementReadRequest) async {
        await feed.readStarted(seq: request.frameSeq)
        if running {
            if pending != nil { skipped += 1 }
            pending = request
            return
        }
        running = true
        Task { await self.run(request) }
    }

    /// Returns once no read is running or queued.
    public func drain() async {
        guard running else { return }
        await withCheckedContinuation { idle.append($0) }
    }

    private func run(_ first: ElementReadRequest) async {
        var next: ElementReadRequest? = first
        while let request = next {
            let read = await reader.read(request)
            lastRead = read
            timings.append(read.seconds)
            if timings.count > Self.keepTimings { timings.removeFirst(timings.count - Self.keepTimings) }
            switch read.outcome {
            case .table(let table, _):
                // Same id as the newest table when unchanged: the feed keeps one
                // entry per id and moves it on to this frame.
                await feed.put(table)
            case .unavailable:
                // Nothing read for this app now: no older table may stand in for it.
                await feed.clear()
            }
            next = pending
            pending = nil
        }
        running = false
        let waiting = idle
        idle.removeAll()
        for c in waiting { c.resume() }
    }
}
