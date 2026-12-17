// Portions derived from Freefall (MIT). See NOTICE.
import Foundation
import Testing

@testable import AppCore

/// A small seeded generator (SplitMix64), so a test sees the same order every run.
struct SeededRandom {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
    mutating func below(_ n: Int) -> Int { Int(next() % UInt64(n)) }
}

/// `text` cut into positioned chunks the way a bad transport hands them over:
/// about one chunk in four delivered twice, neighbours swapped, a late copy
/// of an early chunk, and with `restartAfter` the reply started over from the
/// top (attempt 1) after that many chunks.
func unreliable(_ text: String, chunk: Int, seed: UInt64, restartAfter: Int? = nil) -> [StreamDelta] {
    var rng = SeededRandom(state: seed)
    let s = Array(text.unicodeScalars)
    let parts = stride(from: 0, to: s.count, by: chunk).map { i in
        StreamDelta(String(String.UnicodeScalarView(s[i..<min(i + chunk, s.count)])), offset: i)
    }
    var out: [StreamDelta] = []
    for p in parts {
        out.append(p)
        if rng.unit() < 0.25 { out.append(p) }
    }
    for i in stride(from: 0, to: out.count - 1, by: 3) where rng.unit() < 0.5 {
        out.swapAt(i, i + 1)
    }
    if parts.count > 2 {
        let early = parts[rng.below(parts.count / 2)]
        out.insert(early, at: out.count - 1)
    }
    if let restartAfter {
        let again = parts.map { StreamDelta($0.text, offset: $0.offset, attempt: 1) }
        out = Array(out.prefix(restartAfter)) + again
    }
    return out
}

@Suite struct StreamGuardTests {
    static let plan = "click 100 200\ntype \"cats\"\nclick 300 400\npress return\ndone \"searched\"\n"

    func through(_ chunks: [StreamDelta]) -> (String, StreamGuard) {
        var g = StreamGuard()
        let text = chunks.map { g.feed($0) }.joined()
        return (text, g)
    }

    @Test(arguments: 0..<40) func unreliableDeliveryComesOutOnceAndInOrder(seed: Int) {
        let chunks = unreliable(Self.plan, chunk: 4, seed: UInt64(seed))
        #expect(chunks.map(\.text).joined() != Self.plan)  // really repeated or reordered
        let (text, g) = through(chunks)
        #expect(text == Self.plan)
        #expect(g.missing == 0 && g.diverged == nil)
        #expect(g.repeats + g.reordered > 0)
    }

    @Test(arguments: 0..<20) func aReplyStartedOverRunsOnlyWhatIsNew(seed: Int) {
        let (text, g) = through(unreliable(Self.plan, chunk: 4, seed: UInt64(seed), restartAfter: 6))
        #expect(text == Self.plan)
        #expect(g.restarts == 1 && g.diverged == nil)
    }

    @Test func aRestartWithOtherLinesIsNotTrusted() {
        let (text, g) = through([
            StreamDelta("click 100 200\n", offset: 0), StreamDelta("type ", offset: 14),
            StreamDelta("click 999 999\n", offset: 0, attempt: 1),
        ])
        #expect(text == "click 100 200\ntype ")  // nothing of the second plan
        #expect(g.diverged?.contains("different lines") == true)
    }

    @Test func theSameOffsetWithOtherTextIsNotTrusted() {
        let (text, g) = through([StreamDelta("click 1 1\n", offset: 0), StreamDelta("click 2 2\n", offset: 0)])
        #expect(text == "click 1 1\n")
        #expect(g.diverged != nil)
        // Nothing passes once diverged, positioned or plain.
        var guarded = g
        let plain = guarded.feed("click 3 3\n")
        let positioned = guarded.feed(StreamDelta("click 3 3\n", offset: 10))
        #expect(plain.isEmpty && positioned.isEmpty)
    }

    @Test func aGapThatNeverFillsHoldsBackWhatFollows() {
        let (text, g) = through([StreamDelta("click 1 1\n", offset: 0), StreamDelta("click 3 3\n", offset: 20)])
        #expect(text == "click 1 1\n")
        #expect(g.missing == 1)
    }

    @Test func lateChunksFromAReplacedAttemptAreDropped() {
        let (text, g) = through([StreamDelta("click 1 1\n", offset: 0, attempt: 1), StreamDelta("click 1 1\n", offset: 0)])
        #expect(text == "click 1 1\n")
        #expect(g.repeats == 1)
    }

    @Test func plainTextPassesThroughIncludingIntendedRepeats() {
        var g = StreamGuard()
        let text = g.feed("scroll 1 1 0 300\n") + g.feed("scroll 1 1 0 300\n")
        #expect(text == "scroll 1 1 0 300\nscroll 1 1 0 300\n")
    }

    @Test func pendingChunksAreBounded() {
        var g = StreamGuard()
        for i in 0..<300 { _ = g.feed(StreamDelta("x", offset: 10 + i)) }
        #expect(g.diverged == "too many chunks out of order")
        #expect(g.missing == 0)
    }

    @Test func aNegativeOffsetStopsTheStream() {
        var g = StreamGuard()
        let out = g.feed(StreamDelta("x", offset: -1))
        #expect(out.isEmpty)
        #expect(g.diverged == "a chunk with a negative offset")
    }

    @Test func offsetsCountUnicodeScalars() {
        // "é" as e + combining accent is one Character but two scalars.
        let (text, g) = through([
            StreamDelta("type \"e\u{301}", offset: 0), StreamDelta("\"\n", offset: 8), StreamDelta("\u{301}\"\n", offset: 7),
        ])
        #expect(text == "type \"e\u{301}\"\n")
        #expect(g.diverged == nil && g.repeats == 1)
    }

    @Test func aChunkOverlappingWhatArrivedAddsOnlyTheRest() {
        let (text, g) = through([StreamDelta("click 1", offset: 0), StreamDelta("k 1 1\n", offset: 4)])
        #expect(text == "click 1 1\n")
        #expect(g.diverged == nil)
    }

    /// Through the parser: every line of the plan comes out exactly once, in
    /// order, whatever the transport did, also when each chunk is a single
    /// character.
    @Test(arguments: 0..<30) func eachLineRunsOnce(seed: Int) throws {
        for (chunk, restart) in [(1, nil), (3, nil), (4, 6), (7, 2)] as [(Int, Int?)] {
            var g = StreamGuard()
            var p = try LineParser(width: 1280, height: 800)
            var ran: [String] = []
            for d in unreliable(Self.plan, chunk: chunk, seed: UInt64(seed), restartAfter: restart) {
                ran += p.feed(g.feed(d)).compactMap(\.parsed?.canonical)
            }
            ran += p.flush().compactMap(\.parsed?.canonical)
            #expect(ran == ["click 100 200", "type \"cats\"", "click 300 400", "press return", "done \"searched\""])
        }
    }

    @Test func linesAfterALostChunkNeverRun() throws {
        var g = StreamGuard()
        var p = try LineParser(width: 1280, height: 800)
        var ran: [Command] = []
        for d in [StreamDelta("click 100 200\n", offset: 0), StreamDelta("type \"late\"\n", offset: 30)] {
            ran += p.feed(g.feed(d)).compactMap(\.parsed?.command)
        }
        ran += p.flush().compactMap(\.parsed?.command)
        #expect(ran == [.click(x: 100, y: 200, button: .left, count: 1)])
    }
}

@Suite struct SeenCommandsTests {
    @Test func aCommandDeliveredAgainIsNotTakenTwice() {
        var seen = SeenCommands()
        let taken = ["c_1", "c_2", "c_1", "c_2"].map { seen.take($0) }
        #expect(taken == [true, true, false, false])
        #expect(seen.repeats == 2)
    }

    @Test func aResetStartsOver() {
        var seen = SeenCommands()
        let first = seen.take("c_1")
        seen.reset()
        let again = seen.take("c_1")
        #expect(first && again)
    }

    @Test func memoryIsBoundedOldestFirst() {
        var seen = SeenCommands(capacity: 2)
        let taken = ["a", "b", "c", "c", "b", "a"].map { seen.take($0) }
        // "a" was forgotten when "c" came in.
        #expect(taken == [true, true, true, false, false, true])
    }
}
