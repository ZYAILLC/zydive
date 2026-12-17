import AgentHost
import Foundation
import Testing

@Suite struct JSONRPCTests {
    func parse(_ text: String) -> RPCIncoming { RPCIncoming.parse(Data(text.utf8)) }

    @Test func classifiesRequestsNotificationsAndResponses() {
        #expect(
            parse(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)
                == .request(id: .int(1), method: "tools/list", params: nil))
        #expect(
            parse(#"{"jsonrpc":"2.0","id":"a","method":"tools/call","params":{"name":"look"}}"#)
                == .request(id: .string("a"), method: "tools/call", params: ["name": "look"]))
        #expect(
            parse(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":3}}"#)
                == .notification(method: "notifications/cancelled", params: ["requestId": 3]))
        #expect(parse(#"{"jsonrpc":"2.0","id":9,"result":{}}"#) == .response(id: .int(9), result: [:]))
        #expect(
            parse(#"{"jsonrpc":"2.0","id":9,"error":{"code":-32601,"message":"nope"}}"#)
                == .errorResponse(id: .int(9), code: -32601, message: "nope"))
    }

    @Test func rejectsMalformedMessagesWithTheRightCode() {
        #expect(parse("{not json") == .invalid(id: nil, code: .parseError, reason: "not JSON"))
        #expect(
            parse(#"[{"jsonrpc":"2.0","id":1,"method":"x"}]"#)
                == .invalid(id: nil, code: .invalidRequest, reason: "batches are not supported"))
        #expect(
            parse(#"{"jsonrpc":"1.0","id":4,"method":"x"}"#)
                == .invalid(id: .int(4), code: .invalidRequest, reason: "jsonrpc must be \"2.0\""))
        #expect(
            parse(#"{"jsonrpc":"2.0","id":null,"method":"x"}"#)
                == .invalid(id: nil, code: .invalidRequest, reason: "id must be a string or an integer"))
        #expect(
            parse(#"{"jsonrpc":"2.0","id":1.5,"method":"x"}"#)
                == .invalid(id: nil, code: .invalidRequest, reason: "id must be a string or an integer"))
        #expect(
            parse(#"{"jsonrpc":"2.0","id":2,"method":"x","params":"s"}"#)
                == .invalid(id: .int(2), code: .invalidRequest, reason: "params must be an object or an array"))
        #expect(
            parse(#"{"jsonrpc":"2.0","id":2,"method":""}"#)
                == .invalid(id: .int(2), code: .invalidRequest, reason: "method must be a non-empty string"))
    }

    @Test func repliesAreSingleLinesThatRoundTrip() throws {
        let reply = RPCIncoming.resultReply(id: .string("x"), result: ["text": "line one\nline two"])
        let data = try reply.encodedLine()
        #expect(data.last == 0x0A)
        #expect(data.dropLast().contains(0x0A) == false)
        #expect(RPCIncoming.parse(data.dropLast()) == .response(id: .string("x"), result: ["text": "line one\nline two"]))

        let error = RPCIncoming.errorReply(id: nil, code: .parseError, message: "Parse error")
        #expect(error["id"] == .null)
        #expect(error["error"]?["code"] == .int(-32700))
    }

    @Test func largeIntegerIdsSurviveExactly() {
        let big: Int64 = 9_007_199_254_740_993  // not representable as a Double
        #expect(parse(#"{"jsonrpc":"2.0","id":\#(big),"method":"x"}"#) == .request(id: .int(big), method: "x", params: nil))
    }
}
