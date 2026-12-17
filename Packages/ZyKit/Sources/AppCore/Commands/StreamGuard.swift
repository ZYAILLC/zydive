// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// A piece of a streamed reply that says where it belongs: `offset` is its
/// position (in Unicode scalars) in the reply's text for this `attempt`. A
/// provider that starts the reply over (a retried request, a reconnect that
/// resends) counts `attempt` up and starts again at offset 0.
public struct StreamDelta: Hashable, Sendable {
    public let text: String
    public let offset: Int
    public let attempt: Int

    public init(_ text: String, offset: Int, attempt: Int = 0) {
        self.text = text
        self.offset = offset
        self.attempt = attempt
    }
}

/// Runs each streamed line once.
///
/// The engine runs a command line as soon as it is complete. Transports can
/// hand over the same text twice: a chunk delivered again, chunks out of
/// order, a reconnect or a retried request that starts the reply over.
/// Without a guard the parser would see `click 10 20` twice and click twice.
/// `StreamGuard` turns positioned deltas back into the reply's text, in
/// order and once:
///
/// - a chunk it already has (same offset, same text) is dropped;
/// - a chunk ahead of a gap waits until the gap is filled;
/// - a new attempt passes on only the text beyond what already ran, after
///   checking that it starts with that text. A new attempt that disagrees
///   with what already ran is a different plan: the guard says so
///   (`diverged`) and passes nothing more, so the round stops and the model
///   looks at the screen again instead of running half of two plans.
///
/// Plain text without a position passes through unchanged: the model may
/// write the same line twice on purpose (scroll down, then scroll down).
public struct StreamGuard: Sendable {
    /// Chunks waiting for a gap; beyond this the stream is broken.
    public static let maxPending = 256

    /// Why the stream cannot be trusted any more, or nil.
    public private(set) var diverged: String?
    /// Chunks dropped as already seen.
    public private(set) var repeats = 0
    /// Chunks that waited for an earlier one.
    public private(set) var reordered = 0
    /// Attempts after the first.
    public private(set) var restarts = 0
    /// The current attempt.
    public private(set) var attempt = 0

    /// What was passed on: the reply as the parser saw it.
    private var passed: Scalars = []
    /// This attempt's text, contiguous from offset 0.
    private var got: Scalars = []
    /// Offset -> text, ahead of a gap.
    private var pending: [Int: Scalars] = [:]

    public init() {}

    /// The reply passed on so far.
    public var text: String { passed.string }

    /// Chunks still waiting for a gap that was never filled.
    public var missing: Int { pending.count }

    /// Plain text: passes through (after an earlier divergence, nothing does).
    public mutating func feed(_ chunk: String) -> String {
        guard diverged == nil else { return "" }
        got += chunk.unicodeScalars
        return emit()
    }

    /// A positioned chunk: the new text to pass on ("" when it adds nothing yet).
    public mutating func feed(_ delta: StreamDelta) -> String {
        guard diverged == nil else { return "" }
        if delta.attempt < attempt {
            repeats += 1  // a late chunk from an attempt that was replaced
            return ""
        }
        if delta.attempt > attempt {
            attempt = delta.attempt
            restarts += 1
            got = []
            pending.removeAll()
        }
        let o = delta.offset
        let s = delta.text.scalars
        guard o >= 0 else { return stop("a chunk with a negative offset") }
        let end = o + s.count
        let have = got.count
        if end <= have {
            guard got[o..<end].elementsEqual(s) else {
                return stop("the same part of the reply arrived with different text")
            }
            repeats += 1
            return ""
        }
        if o > have {
            if let waiting = pending[o] {
                guard waiting == s else { return stop("the same part of the reply arrived with different text") }
                repeats += 1
                return ""
            }
            guard pending.count < Self.maxPending else { return stop("too many chunks out of order") }
            pending[o] = s
            reordered += 1
            return ""
        }
        guard got[o...].elementsEqual(s[..<(have - o)]) else {
            return stop("the same part of the reply arrived with different text")
        }
        got += s[(have - o)...]
        drain()
        return emit()
    }

    private mutating func drain() {
        while !pending.isEmpty {
            let ready = pending.keys.filter { $0 <= got.count }.sorted()
            if ready.isEmpty { return }
            for o in ready {
                let s = pending.removeValue(forKey: o)!
                let have = got.count
                if o + s.count <= have {
                    guard got[o..<(o + s.count)].elementsEqual(s) else {
                        _ = stop("the same part of the reply arrived with different text")
                        return
                    }
                    continue
                }
                guard got[o...].elementsEqual(s[..<(have - o)]) else {
                    _ = stop("the same part of the reply arrived with different text")
                    return
                }
                got += s[(have - o)...]
            }
        }
    }

    /// The part of this attempt beyond what already ran, once this attempt
    /// agrees with everything that ran.
    private mutating func emit() -> String {
        guard diverged == nil else { return "" }
        let n = passed.count
        if got.count <= n {
            guard passed[..<got.count].elementsEqual(got) else {
                return stop("the model started its reply over with different lines")
            }
            return ""
        }
        guard got[..<n].elementsEqual(passed) else {
            return stop("the model started its reply over with different lines")
        }
        let new = got[n...]
        passed = got
        return new.string
    }

    private mutating func stop(_ why: String) -> String {
        diverged = why
        pending.removeAll()
        return ""
    }
}
