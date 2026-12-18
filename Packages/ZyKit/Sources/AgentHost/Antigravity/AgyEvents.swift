import Foundation

/// One line of agy's headless `stream-json` output, reduced to what the
/// host needs. Tool outputs are never kept: they may hold screen text or
/// images. Unverified against a real agy: shaped after the published CLI
/// reference (events `init`, `step_update`, `result`).
enum AgyEvent: Hashable, Sendable {
    case initialized(tools: [String], model: String?, agent: String?)
    case step(AgyStep)
    case result(status: String, response: String, error: String?)
    /// Valid JSON of another or unknown kind.
    case other
    /// Not JSON.
    case unreadable

    static func parse(_ line: Data) -> AgyEvent {
        guard let value = try? JSONValue.decode(line), let object = value.objectValue else { return .unreadable }
        switch object["event"]?.stringValue {
        case "init":
            let i = object["init"]?.objectValue ?? [:]
            let tools = i["tools"]?.arrayValue?.compactMap(\.stringValue) ?? []
            return .initialized(tools: tools, model: i["model"]?.stringValue, agent: i["agent"]?.stringValue)
        case "step_update":
            guard let s = object["step_update"]?.objectValue else { return .other }
            return .step(AgyStep(s))
        case "result":
            let r = object["result"]?.objectValue ?? [:]
            let error: String? =
                switch r["error"] {
                case .string(let s)?: s
                case .object(let o)?: o["message"]?.stringValue ?? "error"
                case nil, .null?: nil
                default: "error"
                }
            return .result(
                status: r["status"]?.stringValue ?? "", response: r["response"]?.stringValue ?? "", error: error)
        default:
            return .other
        }
    }
}

/// A `step_update`: a tool call, a piece of the answer, or another step.
struct AgyStep: Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case tool
        case response
        case other
    }

    let index: Int?
    let kind: Kind
    /// `ACTIVE`, `DONE`, …
    let state: String
    let toolName: String?
    /// For `call_mcp_tool` (lazily loaded MCP tools): the server and tool it names.
    let calledServer: String?
    let calledTool: String?
    let textDelta: String?
    let durationSeconds: Double?
    /// The step reported an error (for a tool: refused or failed).
    let failed: Bool
    /// The tool step produced output, so it really ran.
    let hasOutput: Bool

    init(_ s: [String: JSONValue]) {
        index = s["step_index"]?.intValue.map { Int(clamping: $0) }
        kind =
            switch s["step_type"]?.stringValue {
            case "tool": .tool
            case "agent_response": .response
            default: .other
            }
        state = s["state"]?.stringValue ?? ""
        toolName = s["tool_name"]?.stringValue
        textDelta = s["text_delta"]?.stringValue
        durationSeconds =
            switch s["duration_seconds"] {
            case .double(let d)?: d
            case .int(let i)?: Double(i)
            default: nil
            }
        let info = s["tool_info"]?.objectValue ?? [:]
        let parameters = info["parameters"]?.objectValue ?? [:]
        calledServer = parameters["ServerName"]?.stringValue
        calledTool = parameters["ToolName"]?.stringValue
        let error = info["error"] ?? s["error"]
        failed = error != nil && error != .null
        switch info["output"] {
        case nil, .null?: hasOutput = false
        case .string(let o)?: hasOutput = !o.isEmpty
        default: hasOutput = true
        }
    }

    var isDone: Bool { state == "DONE" }
}

/// Which of agy's tools are this app's: `mcp_<server>_<tool>` (eager MCP
/// tools) or `call_mcp_tool` naming the server (lazy ones). The server
/// name may reach agy's tool names with `-` turned into `_`.
struct AgyToolNames: Sendable {
    let server: String

    /// The tool of this app's server that `name` calls (`zydive_look`), or
    /// nil for any other tool.
    func ours(_ name: String) -> String? {
        for prefix in ["mcp_\(server)_", "mcp_\(server.replacingOccurrences(of: "-", with: "_"))_"]
        where name.hasPrefix(prefix) {
            let tool = String(name.dropFirst(prefix.count))
            return MCPTools.names.contains(tool) ? tool : nil
        }
        return nil
    }

    func ours(_ step: AgyStep) -> String? {
        guard let name = step.toolName else { return nil }
        if name == "call_mcp_tool" {
            guard step.calledServer == server, let tool = step.calledTool, MCPTools.names.contains(tool) else {
                return nil
            }
            return tool
        }
        return ours(name)
    }

    /// The lazy-tool entry point: it can only reach a tool through its own
    /// permission rules, which allow this app's server alone.
    static let lazyCall = "call_mcp_tool"
}
