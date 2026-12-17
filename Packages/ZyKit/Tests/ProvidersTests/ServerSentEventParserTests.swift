import Foundation
import Providers
import Testing

@Suite struct ServerSentEventParserTests {
    let stream = Array(
        "event: response.output_text.delta\r\ndata: {\"delta\":\"click 1\"}\r\n\r\n: keep-alive\n\ndata: a\ndata: 世界\nid: 7\n\n"
            .utf8)

    let expected = [
        ServerSentEvent(event: "response.output_text.delta", data: "{\"delta\":\"click 1\"}"),
        ServerSentEvent(event: nil, data: "a\n世界", id: "7"),
    ]

    @Test func parsesAWholeStream() {
        var parser = ServerSentEventParser()
        #expect(parser.feed(stream) == expected)
    }

    @Test(arguments: 1...7)
    func givesTheSameEventsForAnyChunking(chunkSize: Int) {
        var parser = ServerSentEventParser()
        var events: [ServerSentEvent] = []
        var i = 0
        while i < stream.count {
            events += parser.feed(stream[i..<min(i + chunkSize, stream.count)])
            i += chunkSize
        }
        #expect(events == expected)
    }

    @Test func crAndLfInSeparateChunksEndOneLine() {
        var parser = ServerSentEventParser()
        #expect(parser.feed(Array("data: x\r".utf8)).isEmpty)
        #expect(parser.feed(Array("\n\r".utf8)) == [ServerSentEvent(data: "x")])
        #expect(parser.feed(Array("\n".utf8)).isEmpty)  // the \n of the second \r\n, not another blank line
    }

    @Test func dropsAnEventCutOffByTheEndOfTheStream() {
        var parser = ServerSentEventParser()
        #expect(parser.feed(Array("data: complete\n\ndata: cut".utf8)) == [ServerSentEvent(data: "complete")])
    }

    @Test func ignoresEventsWithoutDataAndALeadingByteOrderMark() {
        var parser = ServerSentEventParser()
        let bytes: [UInt8] = [0xEF, 0xBB, 0xBF] + Array("event: ping\n\ndata:no-space\n\n".utf8)
        #expect(parser.feed(bytes) == [ServerSentEvent(data: "no-space")])
    }
}
