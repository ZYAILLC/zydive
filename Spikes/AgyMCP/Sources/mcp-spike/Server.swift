import CryptoKit
import Foundation

/// Minimal dual-era MCP server over stdio (newline-delimited JSON-RPC 2.0).
///
/// - Legacy era (2025-11-25 and earlier): `initialize` handshake, then
///   `tools/list`, `tools/call`, `ping`, `notifications/cancelled`.
/// - Modern era (2026-07-28): no handshake; every request carries
///   `_meta.io.modelcontextprotocol/protocolVersion` and `clientCapabilities`;
///   `server/discover`; results carry `resultType`; `ping` is gone.
final class MCPServer: @unchecked Sendable {
    static let serverName = "zydive-mcp-spike"
    static let serverVersion = "0.0.1"
    static let modernVersions = ["2026-07-28"]
    /// Newest first: used as the fallback answer to an unknown `initialize` version.
    static let legacyVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    static let metaVersion = "io.modelcontextprotocol/protocolVersion"
    static let metaCaps = "io.modelcontextprotocol/clientCapabilities"
    static let metaServerInfo = "io.modelcontextprotocol/serverInfo"

    enum Era: Equatable { case legacy, modern(String) }

    private let log: RunLog
    private let tools: Tools
    private let outLock = NSLock()
    private let stateLock = NSLock()
    private var legacyVersion: String?
    /// In-flight tools/call requests: id key -> cancelled flag.
    private var inflight: [String: Bool] = [:]
    private let group = DispatchGroup()
    private let workQueue = DispatchQueue(label: "mcp.tools", attributes: .concurrent)

    init(log: RunLog, tools: Tools) {
        self.log = log
        self.tools = tools
    }

    // MARK: Main loop

    func run() -> Never {
        signal(SIGPIPE, SIG_IGN)
        log.call(["event": "start", "legacy_versions": .array(Self.legacyVersions.map { .string($0) }),
                  "modern_versions": .array(Self.modernVersions.map { .string($0) }),
                  "auth": .string(tools.authStatus.rawValue)])
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            handle(Data(trimmed.utf8), received: log.monoMs())
        }
        // stdin closed: the client's graceful shutdown signal. Let in-flight calls finish briefly.
        _ = group.wait(timeout: .now() + 3)
        log.call(["event": "shutdown", "reason": "stdin_eof"])
        exit(0)
    }

    // MARK: Message dispatch

    func handle(_ data: Data, received t0: Double) {
        let msg: JSONValue
        do { msg = try JSONValue.decode(data) } catch {
            log.call(["dir": "in", "kind": "unparseable", "bytes": .int(Int64(data.count))])
            sendError(id: .null, code: -32700, message: "Parse error", method: nil, t0: t0)
            return
        }
        if case .array = msg {
            log.call(["dir": "in", "kind": "batch", "bytes": .int(Int64(data.count))])
            sendError(id: .null, code: -32600, message: "Invalid Request: JSON-RPC batching is not supported", method: nil, t0: t0)
            return
        }
        guard let obj = msg.objectValue else {
            sendError(id: .null, code: -32600, message: "Invalid Request: message must be an object", method: nil, t0: t0)
            return
        }
        let rawID = obj["id"]
        let validID: JSONValue? = {
            switch rawID {
            case .some(.string), .some(.int): return rawID
            default: return nil
            }
        }()
        // A response from the client: this server never sends requests, so just log it.
        if obj["method"] == nil, obj["result"] != nil || obj["error"] != nil {
            log.call(["dir": "in", "kind": "response", "id": rawID ?? .null])
            return
        }
        guard obj["jsonrpc"] == .string("2.0"), let method = obj["method"]?.stringValue else {
            sendError(id: validID ?? .null, code: -32600, message: "Invalid Request: need jsonrpc \"2.0\" and a string method", method: nil, t0: t0)
            return
        }
        if rawID != nil && validID == nil {
            // MCP: ids must be a string or an integer, never null.
            sendError(id: .null, code: -32600, message: "Invalid Request: id must be a string or an integer", method: method, t0: t0)
            return
        }
        let params = obj["params"]
        if let params, !params.isObject {
            if let id = validID {
                sendError(id: id, code: -32602, message: "Invalid params: params must be an object", method: method, t0: t0)
            }
            return
        }
        guard let id = validID else {
            handleNotification(method: method, params: params?.objectValue ?? [:])
            return
        }
        log.call(["dir": "in", "kind": "request", "method": .string(method), "id": id, "bytes": .int(Int64(data.count))])
        handleRequest(id: id, method: method, params: params?.objectValue ?? [:], t0: t0)
    }

    private func handleNotification(method: String, params: [String: JSONValue]) {
        switch method {
        case "notifications/initialized":
            // Nothing to record: this server already answers legacy requests
            // once `initialize` succeeded, so the notification is only logged.
            log.call(["dir": "in", "kind": "notification", "method": .string(method)])
        case "notifications/cancelled":
            let target = params["requestId"]
            var known = false
            if let target {
                let key = Self.key(target)
                stateLock.withLock {
                    if inflight[key] != nil { inflight[key] = true; known = true }
                }
            }
            log.call(["dir": "in", "kind": "notification", "method": .string(method),
                      "request_id": target ?? .null, "known": .bool(known),
                      "reason": params["reason"] ?? .null])
        default:
            // Unknown notifications are ignored (no response allowed).
            log.call(["dir": "in", "kind": "notification", "method": .string(method), "ignored": true])
        }
    }

    private func handleRequest(id: JSONValue, method: String, params: [String: JSONValue], t0: Double) {
        if method == "initialize" {
            handleInitialize(id: id, params: params, t0: t0)
            return
        }
        // Decide the era of this request.
        let meta = params["_meta"]?.objectValue
        let era: Era
        if let v = meta?[Self.metaVersion]?.stringValue {
            guard Self.modernVersions.contains(v) else {
                let supported = (Self.modernVersions + Self.legacyVersions).map { JSONValue.string($0) }
                sendError(id: id, code: -32022, message: "Unsupported protocol version",
                          data: ["supported": .array(supported), "requested": .string(v)], method: method, t0: t0)
                return
            }
            guard meta?[Self.metaCaps]?.isObject == true else {
                sendError(id: id, code: -32602, message: "Invalid params: missing _meta \(Self.metaCaps)", method: method, t0: t0)
                return
            }
            era = .modern(v)
        } else if method == "server/discover" {
            era = .modern(Self.modernVersions[0])  // lenient: answer the probe even without _meta
        } else if stateLock.withLock({ legacyVersion != nil }) || method == "ping" {
            era = .legacy
        } else {
            sendError(id: id, code: -32602,
                      message: "Invalid params: missing _meta \(Self.metaVersion) and no initialize handshake. Supported versions: "
                          + (Self.modernVersions + Self.legacyVersions).joined(separator: ", "),
                      method: method, t0: t0)
            return
        }

        switch method {
        case "server/discover":
            let result: JSONValue = [
                "supportedVersions": .array((Self.modernVersions + Self.legacyVersions).map { .string($0) }),
                "capabilities": ["tools": ["listChanged": false]],
                "instructions": .string(Tools.instructions),
                "ttlMs": 3_600_000,
                "cacheScope": "private",
            ]
            sendResult(id: id, result: result, era: era, method: method, t0: t0)
        case "ping":
            if era == .legacy {
                sendResult(id: id, result: [:], era: era, method: method, t0: t0)
            } else {
                sendError(id: id, code: -32601, message: "Method not found: ping was removed in protocol 2026-07-28", method: method, t0: t0)
            }
        case "tools/list":
            if params["cursor"] != nil {
                sendError(id: id, code: -32602, message: "Invalid params: unknown cursor", method: method, t0: t0)
                return
            }
            var result: [String: JSONValue] = ["tools": .array(Tools.definitions)]
            if case .modern = era {
                result["ttlMs"] = 300_000
                result["cacheScope"] = "private"
            }
            sendResult(id: id, result: .object(result), era: era, method: method, t0: t0)
        case "tools/call":
            handleToolCall(id: id, params: params, era: era, t0: t0)
        default:
            sendError(id: id, code: -32601, message: "Method not found: \(method)", method: method, t0: t0)
        }
    }

    private func handleInitialize(id: JSONValue, params: [String: JSONValue], t0: Double) {
        guard let requested = params["protocolVersion"]?.stringValue else {
            sendError(id: id, code: -32602, message: "Invalid params: protocolVersion is required", method: "initialize", t0: t0)
            return
        }
        let already = stateLock.withLock { legacyVersion != nil }
        if already {
            sendError(id: id, code: -32600, message: "Invalid Request: initialize was already completed", method: "initialize", t0: t0)
            return
        }
        // Legacy negotiation: echo a supported version, otherwise offer our newest legacy version.
        let negotiated = Self.legacyVersions.contains(requested) ? requested : Self.legacyVersions[0]
        stateLock.withLock { legacyVersion = negotiated }
        let clientName = params["clientInfo"]?["name"] ?? .null
        log.call(["event": "negotiated", "requested": .string(requested), "negotiated": .string(negotiated), "client": clientName])
        let result: JSONValue = [
            "protocolVersion": .string(negotiated),
            "capabilities": ["tools": ["listChanged": false]],
            "serverInfo": ["name": .string(Self.serverName), "title": "ZyDive MCP spike", "version": .string(Self.serverVersion)],
            "instructions": .string(Tools.instructions),
        ]
        sendResult(id: id, result: result, era: .legacy, method: "initialize", t0: t0)
    }

    private func handleToolCall(id: JSONValue, params: [String: JSONValue], era: Era, t0: Double) {
        guard let name = params["name"]?.stringValue else {
            sendError(id: id, code: -32602, message: "Invalid params: tool name is required", method: "tools/call", t0: t0)
            return
        }
        let args: [String: JSONValue]
        switch params["arguments"] {
        case .none, .some(.null): args = [:]
        case .some(.object(let o)): args = o
        default:
            sendError(id: id, code: -32602, message: "Invalid params: arguments must be an object", method: "tools/call", t0: t0)
            return
        }
        guard Tools.names.contains(name) else {
            sendError(id: id, code: -32602, message: "Unknown tool: \(name)", method: "tools/call", t0: t0)
            return
        }
        let key = Self.key(id)
        let duplicate: Bool = stateLock.withLock {
            if inflight[key] != nil { return true }
            inflight[key] = false
            return false
        }
        if duplicate {
            sendError(id: id, code: -32600, message: "Invalid Request: duplicate in-flight id", method: "tools/call", t0: t0)
            return
        }
        group.enter()
        workQueue.async { [self] in
            defer { group.leave() }
            let isCancelled: @Sendable () -> Bool = { [self] in stateLock.withLock { inflight[key] ?? false } }
            let outcome = tools.call(name: name, arguments: args, callID: id, isCancelled: isCancelled)
            let cancelled = stateLock.withLock { inflight.removeValue(forKey: key) ?? false }
            if cancelled || outcome == nil {
                // Cancelled: MUST NOT respond.
                log.call(["dir": "out", "kind": "suppressed_cancelled", "method": "tools/call", "tool": .string(name), "id": id,
                          "latency_ms": .double(log.monoMs() - t0)])
                return
            }
            sendResult(id: id, result: outcome!, era: era, method: "tools/call", tool: name, t0: t0)
        }
    }

    // MARK: Output

    private func sendResult(id: JSONValue, result: JSONValue, era: Era, method: String, tool: String? = nil, t0: Double) {
        var r = result.objectValue ?? [:]
        if case .modern = era {
            r["resultType"] = "complete"
            var meta = r["_meta"]?.objectValue ?? [:]
            meta[Self.metaServerInfo] = ["name": .string(Self.serverName), "version": .string(Self.serverVersion)]
            r["_meta"] = .object(meta)
        }
        let msg: JSONValue = ["jsonrpc": "2.0", "id": id, "result": .object(r)]
        let bytes = write(msg)
        var f: [String: JSONValue] = ["dir": "out", "kind": "result", "method": .string(method), "id": id,
                                      "era": .string(era == .legacy ? "legacy" : "modern"),
                                      "bytes": .int(Int64(bytes)), "latency_ms": .double(log.monoMs() - t0)]
        if let tool { f["tool"] = .string(tool) }
        if let isErr = r["isError"] { f["is_error"] = isErr }
        log.call(f)
    }

    private func sendError(id: JSONValue, code: Int, message: String, data: JSONValue? = nil, method: String?, t0: Double) {
        var err: [String: JSONValue] = ["code": .int(Int64(code)), "message": .string(message)]
        if let data { err["data"] = data }
        _ = write(["jsonrpc": "2.0", "id": id, "error": .object(err)])
        log.call(["dir": "out", "kind": "error", "method": method.map { .string($0) } ?? .null, "id": id,
                  "code": .int(Int64(code)), "latency_ms": .double(log.monoMs() - t0)])
    }

    private func write(_ msg: JSONValue) -> Int {
        let line = msg.encodedLine()
        outLock.lock()
        defer { outLock.unlock() }
        do {
            try FileHandle.standardOutput.write(contentsOf: line)
        } catch {
            // Client went away. Nothing useful left to do.
            log.call(["event": "shutdown", "reason": "stdout_closed"])
            exit(0)
        }
        return line.count
    }

    static func key(_ id: JSONValue) -> String {
        switch id {
        case .int(let i): return "i:\(i)"
        case .string(let s): return "s:\(s)"
        default: return "x:\(id)"
        }
    }
}

extension Data {
    var sha256Hex: String { SHA256.hash(data: self).map { String(format: "%02x", $0) }.joined() }
}
