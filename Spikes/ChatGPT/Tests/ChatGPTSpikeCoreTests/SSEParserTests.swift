import Testing
@testable import ChatGPTSpikeCore

@Suite struct SSEParserTests {
    func parseAll(_ raw: String, chunk: Int) -> [SSEEvent] {
        var p = SSEParser()
        var out: [SSEEvent] = []
        let bytes = Array(raw.utf8)
        var i = 0
        while i < bytes.count {
            out += p.feed(bytes[i..<min(i + chunk, bytes.count)])
            i += chunk
        }
        return out
    }

    @Test func splitsOnAnyLineEndingAndChunking() {
        let raw = "event: a\r\ndata: {\"x\":1}\r\n\r\n: comment\n\ndata: 你好\rdata: 世界\r\r"
        for chunk in 1...7 {
            let evs = parseAll(raw, chunk: chunk)
            #expect(evs == [SSEEvent(event: "a", data: "{\"x\":1}"), SSEEvent(event: nil, data: "你好\n世界")], "chunk \(chunk)")
        }
    }

    @Test func eventWithoutDataIsDropped() {
        #expect(parseAll("event: ping\n\n", chunk: 3).isEmpty)
    }

    @Test func textLines() {
        var s = TextLineSplitter()
        #expect(s.feed("Sure.\ncli").isEmpty == false)
        #expect(s.feed("ck 10 20") == [])
        #expect(s.feed("\r\n") == ["click 10 20"])
        #expect(s.flush() == nil)
    }
}

@Suite struct CommandDetectorTests {
    @Test func detects() {
        #expect(CommandDetector.detect("click 640 400", width: 1280, height: 800)?.x == 640)
        #expect(CommandDetector.detect("- `click 640, 400`", width: 1280, height: 800)?.y == 400)
        #expect(CommandDetector.detect("1. click(5, 6)", width: 1280, height: 800)?.x == 5)
        #expect(CommandDetector.detect("click 640 400 right x2", width: 1280, height: 800) != nil)
        #expect(CommandDetector.detect("Click 10 10", width: 1280, height: 800) != nil)
    }

    @Test func rejects() {
        #expect(CommandDetector.detect("Click the Export button", width: 1280, height: 800) == nil)
        #expect(CommandDetector.detect("click 1280 10", width: 1280, height: 800) == nil)
        #expect(CommandDetector.detect("click 10", width: 1280, height: 800) == nil)
        #expect(CommandDetector.detect("type \"half", width: 1280, height: 800) == nil)
        #expect(CommandDetector.detect("```", width: 1280, height: 800) == nil)
    }
}
