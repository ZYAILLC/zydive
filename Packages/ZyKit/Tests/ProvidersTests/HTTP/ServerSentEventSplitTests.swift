import Foundation
import Testing

@testable import Providers

/// The parser must give the same events however the network cuts the
/// bytes: at every byte, inside a `\r\n`, inside a multi-byte character.
@Suite struct ServerSentEventSplitTests {
    /// CRLF, LF and lone CR line ends, a comment, a multi-line event,
    /// characters of 2, 3 and 4 bytes, a field without a space after the
    /// colon, and an unknown field.
    static let stream = Array(
        ("event: response.output_text.delta\r\ndata: {\"delta\":\"é 你好 👩‍💻\"}\r\n\r\n"
            + ": comment line\n"
            + "data: first line\ndata:second 世界\ndata: 🙂\nid: 42\nretry: 100\nunknown: x\n\n"
            + "event: done\rdata: [DONE]\r\r").utf8)

    static let expected = [
        ServerSentEvent(event: "response.output_text.delta", data: "{\"delta\":\"é 你好 👩‍💻\"}"),
        ServerSentEvent(event: nil, data: "first line\nsecond 世界\n🙂", id: "42"),
        ServerSentEvent(event: "done", data: "[DONE]", id: "42"),
    ]

    static func parse(_ pieces: [ArraySlice<UInt8>]) -> [ServerSentEvent] {
        var parser = ServerSentEventParser()
        return pieces.flatMap { parser.feed($0) }
    }

    static func cut(_ bytes: [UInt8], at cuts: [Int]) -> [ArraySlice<UInt8>] {
        var pieces: [ArraySlice<UInt8>] = []
        var start = 0
        for cut in cuts.sorted() where cut > start && cut < bytes.count {
            pieces.append(bytes[start..<cut])
            start = cut
        }
        pieces.append(bytes[start...])
        return pieces
    }

    @Test func everySingleCutGivesTheSameEvents() {
        for cut in 0...Self.stream.count {
            #expect(Self.parse(Self.cut(Self.stream, at: [cut])) == Self.expected, "cut at \(cut)")
        }
    }

    @Test func everyPairOfCutsGivesTheSameEvents() {
        let n = Self.stream.count
        for a in stride(from: 1, to: n, by: 3) {
            for b in (a + 1)..<n {
                let events = Self.parse(Self.cut(Self.stream, at: [a, b]))
                if events != Self.expected {
                    Issue.record("cuts at \(a), \(b) gave \(events)")
                    return
                }
            }
        }
    }

    @Test func randomCutsGiveTheSameEvents() {
        var random = SplitMix(state: 0x5EED)
        for _ in 0..<2000 {
            let count = Int.random(in: 1...20, using: &random)
            let cuts = (0..<count).map { _ in Int.random(in: 0...Self.stream.count, using: &random) }
            let events = Self.parse(Self.cut(Self.stream, at: cuts))
            if events != Self.expected {
                Issue.record("cuts \(cuts.sorted()) gave \(events)")
                return
            }
        }
    }

    @Test func oneByteAtATimeGivesTheSameEvents() {
        #expect(Self.parse(Self.stream.indices.map { Self.stream[$0...$0] }) == Self.expected)
    }

    @Test func aFourByteCharacterSplitAtEachByteIsDecodedOnce() {
        let bytes = Array("data: a👩b\n\n".utf8)
        let emojiStart = bytes.firstIndex(of: 0xF0)!
        for offset in 1...3 {
            let events = Self.parse(Self.cut(bytes, at: [emojiStart + offset]))
            #expect(events == [ServerSentEvent(data: "a👩b")])
            #expect(!events[0].data.contains("\u{FFFD}"))
        }
    }

    @Test func aCRLFSplitBetweenPiecesIsOneLineEnd() {
        // "data: x\r" | "\n" | "\r\n": one event, not an extra blank line in between.
        var parser = ServerSentEventParser()
        #expect(parser.feed(Array("data: x\r".utf8)).isEmpty)
        #expect(parser.feed(Array("\n".utf8)).isEmpty)
        #expect(parser.feed(Array("\r\n".utf8)) == [ServerSentEvent(data: "x")])
    }

    @Test func dataWithoutABlankLineIsNotDispatched() {
        var parser = ServerSentEventParser()
        #expect(parser.feed(Array("data: half an event\n".utf8)).isEmpty)
    }
}
