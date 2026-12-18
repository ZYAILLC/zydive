import AppCore
import Foundation
import Testing

@testable import AgentHost

/// The command line, the run-only settings, the MCP configuration, the
/// agent and agy's stream-json events.
struct AgyLaunchTests {
    @Test func theCommandLineNeverSkipsPermissionsNorUsesPrint() {
        let args = AgyLaunch.arguments(settings: "{}", model: "m1", printTimeout: "10m")
        #expect(!args.contains("--dangerously-skip-permissions"))
        #expect(!args.contains("-p") && !args.contains("--print"))
        #expect(args == [
            "--agent", Brand.slug, "--input-format", "stream-json", "--output-format", "stream-json",
            "--print-timeout", "10m", "--settings", "{}", "--model", "m1",
        ])
        #expect(!AgyLaunch.arguments(settings: "{}", model: nil, printTimeout: "10m").contains("--model"))
        #expect(!AgyLaunch.arguments(settings: "{}", model: "", printTimeout: "10m").contains("--model"))
    }

    @Test func theSettingsAllowOnlyThisServerAndDenyAgysOwnTools() throws {
        let s = AgyLaunch.settings(server: "\(Brand.slug)-abc")
        #expect(s["permissions"]?["allow"] == .array([.string("mcp(\(Brand.slug)-abc/*)")]))
        #expect(
            s["permissions"]?["deny"]?.arrayValue?.compactMap(\.stringValue)
                == ["command(*)", "read_file(*)", "write_file(*)", "read_url(*)", "execute_url(*)"])
        #expect(s["agentMode"] == .string(""))
        #expect(s["trustedWorkspaces"] == nil)
        let compact = String(decoding: try AgyLaunch.encode(s), as: UTF8.self)
        #expect(!compact.contains("\n"))
        let trusting = AgyLaunch.settings(server: "\(Brand.slug)-abc", trusted: "/data/agy-workspace")
        #expect(trusting["trustedWorkspaces"] == ["/data/agy-workspace"])
        #expect(trusting["permissions"] == s["permissions"])
    }

    @Test func theMCPConfigurationNamesTheHelperTheReferenceAndTheToolsOnly() {
        let c = AgyLaunch.mcpConfig(
            server: "s-1", helper: AgyHelper(command: "/A/helper", arguments: ["--lang", "zh-Hans"]),
            reference: "zyh_ref", toolTimeout: 900)
        let entry = c["mcpServers"]?["s-1"]
        #expect(entry?["command"] == "/A/helper")
        #expect(entry?["args"] == ["--lang", "zh-Hans"])
        #expect(entry?["env"] == .object([MCPProtocol.tokenVariable: "zyh_ref"]))
        #expect(entry?["env"]?.objectValue?.count == 1)
        #expect(Set(entry?["enabledTools"]?.arrayValue?.compactMap(\.stringValue) ?? []) == MCPTools.names)
        #expect(entry?["tools"]?[MCPTools.act]?["eager"] == true)
        #expect(entry?["timeoutSeconds"] == 900)
    }

    @Test func theAgentLeavesOutAgysDefaultsAndKnowsTheTools() {
        let full = AgyLaunch.agentFile(imagesShown: true)
        #expect(full.hasPrefix("---\nname: \(Brand.slug)\n"))
        #expect(full.contains("excludeDefaultComponents: true"))
        for tool in MCPTools.names { #expect(full.contains("`\(tool)`"), "\(tool)") }
        #expect(full.contains("a screenshot (image)"))
        let text = AgyLaunch.agentFile(imagesShown: false)
        #expect(text.contains("You do not get the screenshot itself"))
        #expect(!text.contains("a screenshot (image)"))
    }

    @Test func aUserTurnIsOneLineOfStreamJSON() throws {
        let line = try AgyLaunch.userEvent("line one\nline \"two\"")
        #expect(line.last == 0x0A)
        #expect(line.dropLast().contains(0x0A) == false)
        let v = try JSONValue.decode(line.dropLast())
        #expect(v["event"] == "user")
        #expect(v["message"]?["content"] == "line one\nline \"two\"")
    }

    // MARK: events

    @Test func eventsAreReadWithoutKeepingToolOutput() {
        let initLine = #"{"event":"init","init":{"tools":["mcp_zd-1_zydive_look","run_command"],"model":"m","agent":"a"}}"#
        #expect(AgyEvent.parse(Data(initLine.utf8)) == .initialized(tools: ["mcp_zd-1_zydive_look", "run_command"], model: "m", agent: "a"))
        let step = #"{"event":"step_update","step_update":{"step_index":3,"step_type":"tool","state":"DONE","tool_name":"x","duration_seconds":2,"tool_info":{"output":"secret screen text"}}}"#
        guard case .step(let s) = AgyEvent.parse(Data(step.utf8)) else {
            Issue.record("not a step")
            return
        }
        #expect(s.index == 3 && s.kind == .tool && s.isDone && s.hasOutput && !s.failed && s.durationSeconds == 2)
        #expect(!String(describing: s).contains("secret"))
        let failed = #"{"event":"step_update","step_update":{"step_type":"tool","state":"DONE","tool_name":"x","tool_info":{"error":{"message":"no"}}}}"#
        guard case .step(let f) = AgyEvent.parse(Data(failed.utf8)) else {
            Issue.record("not a step")
            return
        }
        #expect(f.failed && !f.hasOutput)
        let result = #"{"event":"result","result":{"status":"SUCCESS","response":"ok"}}"#
        #expect(AgyEvent.parse(Data(result.utf8)) == .result(status: "SUCCESS", response: "ok", error: nil))
        #expect(AgyEvent.parse(Data(#"{"event":"later"}"#.utf8)) == .other)
        #expect(AgyEvent.parse(Data("not json".utf8)) == .unreadable)
    }

    @Test func onlyThisServersToolsCountAsOurs() {
        let names = AgyToolNames(server: "zd-1a")
        #expect(names.ours("mcp_zd-1a_\(MCPTools.look)") == MCPTools.look)
        #expect(names.ours("mcp_zd_1a_\(MCPTools.act)") == MCPTools.act)
        #expect(names.ours("mcp_zd-1a_something_else") == nil)
        #expect(names.ours("mcp_other_\(MCPTools.look)") == nil)
        #expect(names.ours("run_command") == nil)
        func lazy(_ server: String, _ tool: String) -> AgyStep {
            AgyStep([
                "step_type": "tool", "state": "DONE", "tool_name": "call_mcp_tool",
                "tool_info": ["parameters": ["ServerName": .string(server), "ToolName": .string(tool)]],
            ])
        }
        #expect(names.ours(lazy("zd-1a", MCPTools.done)) == MCPTools.done)
        #expect(names.ours(lazy("users-own", MCPTools.done)) == nil)
        #expect(names.ours(AgyStep(["step_type": "tool", "tool_name": "call_mcp_tool"])) == nil)
    }
}
