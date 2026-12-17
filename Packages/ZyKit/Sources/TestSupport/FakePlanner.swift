import AppCore
import Foundation
import Synchronization

/// Errors a `FakePlanner` stream can end with.
public enum FakePlannerError: Error, Hashable, Sendable {
    /// The connection dropped in the middle of the reply.
    case disconnected
    /// The server answered with an HTTP error status.
    case server(status: Int)
    /// `stream` was called more often than the script has replies.
    case noReplyLeft
}

/// One scripted model reply: what `FakePlanner.stream` sends for one request.
public struct FakeReply: Sendable {
    public enum Step: Sendable {
        /// One streamed piece of text.
        case text(String)
        case usage(TokenUsage)
        /// Waits this many seconds of the planner's clock before the next step.
        case delay(Double)
        /// Ends the stream with this error (a dropped connection, a server error).
        case fail(any Error)
        /// Sends nothing more and never finishes; only cancelling the
        /// consumer ends it. Models a stalled connection.
        case stall
    }

    public var steps: [Step]
    /// Whether `.finished` is sent after the last step. False models a
    /// stream that closes without the end marker.
    public var sendsFinished: Bool

    public init(_ steps: [Step], sendsFinished: Bool = true) {
        self.steps = steps
        self.sendsFinished = sendsFinished
    }

    /// The lines joined with newlines (and a final newline), sent in one piece.
    public static func lines(_ lines: String...) -> FakeReply {
        FakeReply([.text(lines.joined(separator: "\n") + "\n")])
    }

    /// `text` in pieces of `size` characters (the last may be shorter).
    public static func text(_ text: String, chunkSize size: Int) -> FakeReply {
        FakeReply(chunks(text, size: size).map(Step.text))
    }

    /// `text` cut at the given character offsets, for example `[3, 10]`
    /// sends characters 0..<3, 3..<10 and 10..<end.
    public static func text(_ text: String, cutAt offsets: [Int]) -> FakeReply {
        FakeReply(pieces(text, cutAt: offsets).map(Step.text))
    }

    /// The first `count` characters of `text` in pieces of `size`, then a
    /// dropped connection.
    public static func disconnect(after count: Int, of text: String, chunkSize size: Int = 8) -> FakeReply {
        let sent = String(text.prefix(count))
        return FakeReply(chunks(sent, size: size).map(Step.text) + [.fail(FakePlannerError.disconnected)])
    }

    /// One reply per cut position: `text` split in two at every character
    /// offset from 1 to `count - 1`. For "the stream may be cut anywhere" tests.
    public static func everyCut(of text: String) -> [FakeReply] {
        (1..<max(1, text.count)).map { FakeReply.text(text, cutAt: [$0]) }
    }

    /// `text` in pieces of `size` characters.
    public static func chunks(_ text: String, size: Int) -> [String] {
        precondition(size > 0, "chunk size must be positive")
        var out: [String] = []
        var rest = Substring(text)
        while !rest.isEmpty {
            out.append(String(rest.prefix(size)))
            rest = rest.dropFirst(size)
        }
        return out
    }

    /// `text` cut at the given character offsets (sorted, out-of-range and
    /// repeated offsets ignored). Empty pieces are never produced.
    public static func pieces(_ text: String, cutAt offsets: [Int]) -> [String] {
        let characters = Array(text)
        let cuts = Set(offsets.filter { $0 > 0 && $0 < characters.count }).sorted()
        var out: [String] = []
        var start = 0
        for cut in cuts + [characters.count] where cut > start {
            out.append(String(characters[start..<cut]))
            start = cut
        }
        return out
    }
}

/// A `Planner` that plays back scripted replies, one per `stream` call.
///
/// Delays run on the given clock, so with a `TestClock` nothing is sent
/// until the test advances time. Every request is recorded, and the planner
/// counts how many streams finished, failed or were cancelled by the
/// consumer, so tests can check that a stopped task really closed its stream.
public final class FakePlanner: Planner {
    public struct Counts: Hashable, Sendable {
        public var started = 0
        public var finished = 0
        public var failed = 0
        /// Streams the consumer stopped reading (cancelled or dropped).
        public var cancelled = 0
    }

    private struct State {
        var replies: [FakeReply]
        var requests: [PlanRequest] = []
        var counts = Counts()
        /// Pieces of text actually handed to consumers, per stream.
        var sent: [[String]] = []
    }

    public let info: ModelInfo
    private let clock: any SessionClock
    private let state: Mutex<State>

    public init(_ replies: [FakeReply], clock: any SessionClock = TestClock(), info: ModelInfo = .fake) {
        self.info = info
        self.clock = clock
        self.state = Mutex(State(replies: replies))
    }

    /// Adds replies for later `stream` calls.
    public func enqueue(_ replies: FakeReply...) {
        state.withLock { $0.replies.append(contentsOf: replies) }
    }

    /// Every request received, in order.
    public var requests: [PlanRequest] { state.withLock { $0.requests } }
    public var counts: Counts { state.withLock { $0.counts } }
    /// Replies not used yet.
    public var remainingReplies: Int { state.withLock { $0.replies.count } }
    /// The text pieces each stream actually delivered, one array per stream.
    public var sentText: [[String]] { state.withLock { $0.sent } }

    public func stream(_ request: PlanRequest) -> AsyncThrowingStream<PlanEvent, any Error> {
        let (reply, index) = state.withLock { s -> (FakeReply?, Int) in
            s.requests.append(request)
            s.counts.started += 1
            s.sent.append([])
            return (s.replies.isEmpty ? nil : s.replies.removeFirst(), s.sent.count - 1)
        }
        let (stream, continuation) = AsyncThrowingStream<PlanEvent, any Error>.makeStream()
        guard let reply else {
            state.withLock { $0.counts.failed += 1 }
            continuation.finish(throwing: FakePlannerError.noReplyLeft)
            return stream
        }
        let clock = self.clock
        let task = Task { [self] in
            for step in reply.steps {
                if Task.isCancelled { return }
                switch step {
                case .text(let piece):
                    state.withLock { $0.sent[index].append(piece) }
                    if case .terminated = continuation.yield(.text(piece)) {
                        state.withLock { _ = $0.sent[index].popLast() }
                        return
                    }
                case .usage(let usage):
                    if case .terminated = continuation.yield(.usage(usage)) { return }
                case .delay(let seconds):
                    do { try await clock.sleep(seconds: seconds) } catch { return }
                case .fail(let error):
                    state.withLock { $0.counts.failed += 1 }
                    continuation.finish(throwing: error)
                    return
                case .stall:
                    // Park until the consumer goes away.
                    while !Task.isCancelled {
                        do { try await clock.sleep(seconds: 3600) } catch { return }
                    }
                    return
                }
            }
            // Counted before the consumer can see the end, so a test that
            // just read `.finished` also sees the count.
            state.withLock { $0.counts.finished += 1 }
            if reply.sendsFinished { continuation.yield(.finished) }
            continuation.finish()
        }
        continuation.onTermination = { [self] termination in
            if case .cancelled = termination {
                self.state.withLock { $0.counts.cancelled += 1 }
            }
            task.cancel()
        }
        return stream
    }
}

extension ModelInfo {
    /// A made-up model for tests: pixel coordinates, sees images.
    public static let fake = ModelInfo(
        vendor: "fake", model: "fake-planner", displayName: "Fake planner", seesImages: true, coordinates: .pixels)
}
