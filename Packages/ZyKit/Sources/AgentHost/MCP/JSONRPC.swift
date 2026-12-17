import Foundation

/// A JSON-RPC 2.0 request id. Only strings and integers are accepted; null,
/// fractional and other ids are rejected as invalid requests.
public enum RPCID: Hashable, Sendable {
    case int(Int64)
    case string(String)

    public var json: JSONValue {
        switch self {
        case .int(let i): .int(i)
        case .string(let s): .string(s)
        }
    }
}

/// Standard JSON-RPC 2.0 error codes used by the MCP server.
public enum RPCErrorCode: Int64, Sendable {
    case parseError = -32700
    case invalidRequest = -32600
    case methodNotFound = -32601
    case invalidParams = -32602
    case internalError = -32603
}

/// One incoming line, classified. Batches are not part of MCP and are rejected.
public enum RPCIncoming: Hashable, Sendable {
    case request(id: RPCID, method: String, params: JSONValue?)
    case notification(method: String, params: JSONValue?)
    case response(id: RPCID, result: JSONValue)
    case errorResponse(id: RPCID?, code: Int64, message: String)
    /// Not acceptable. `id` is set when the bad message still carried a usable
    /// id, so the error reply can reference it.
    case invalid(id: RPCID?, code: RPCErrorCode, reason: String)

    /// Classifies one newline-delimited message.
    public static func parse(_ line: Data) -> RPCIncoming {
        let value: JSONValue
        do {
            value = try JSONDecoder().decode(JSONValue.self, from: line)
        } catch {
            return .invalid(id: nil, code: .parseError, reason: "not JSON")
        }
        if case .array = value {
            return .invalid(id: nil, code: .invalidRequest, reason: "batches are not supported")
        }
        guard let object = value.objectValue else {
            return .invalid(id: nil, code: .invalidRequest, reason: "message must be an object")
        }
        let id: RPCID? = switch object["id"] {
        case .int(let i): .int(i)
        case .string(let s): .string(s)
        default: nil
        }
        let hasID = object["id"] != nil
        guard object["jsonrpc"] == .string("2.0") else {
            return .invalid(id: id, code: .invalidRequest, reason: "jsonrpc must be \"2.0\"")
        }
        if hasID, id == nil, object["method"] != nil {
            return .invalid(id: nil, code: .invalidRequest, reason: "id must be a string or an integer")
        }
        let params = object["params"]
        if let params {
            switch params {
            case .object, .array: break
            default: return .invalid(id: id, code: .invalidRequest, reason: "params must be an object or an array")
            }
        }
        if let method = object["method"] {
            guard let name = method.stringValue, !name.isEmpty else {
                return .invalid(id: id, code: .invalidRequest, reason: "method must be a non-empty string")
            }
            if let id { return .request(id: id, method: name, params: params) }
            return .notification(method: name, params: params)
        }
        if let error = object["error"]?.objectValue {
            guard case .int(let code) = error["code"], let message = error["message"]?.stringValue else {
                return .invalid(id: id, code: .invalidRequest, reason: "malformed error object")
            }
            return .errorResponse(id: id, code: code, message: message)
        }
        if let result = object["result"], let id {
            return .response(id: id, result: result)
        }
        return .invalid(id: id, code: .invalidRequest, reason: "neither request, notification nor response")
    }

    /// An error reply. Send it only for requests and invalid messages;
    /// notifications and responses never get a reply.
    public static func errorReply(id: RPCID?, code: RPCErrorCode, message: String) -> JSONValue {
        [
            "jsonrpc": "2.0",
            "id": id?.json ?? .null,
            "error": ["code": .int(code.rawValue), "message": .string(message)],
        ]
    }

    public static func resultReply(id: RPCID, result: JSONValue) -> JSONValue {
        ["jsonrpc": "2.0", "id": id.json, "result": result]
    }
}
