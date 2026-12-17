import Foundation

/// User-facing CLI text. English is the default; set ZYDIVE_LANG=zh-Hans (or pass
/// --lang zh-Hans) for Simplified Chinese. The system language is not used.
enum L10n {
    nonisolated(unsafe) static var chinese = false

    static func t(_ key: String) -> String {
        let table: [String: (String, String)] = [
            "usage": ("""
                Usage: mcp-spike [serve]            Run the MCP server on stdin/stdout
                       mcp-spike token-create [--ttl SECONDS]
                                                    Create a one-time token in the Keychain; prints its reference only
                       mcp-spike token-check REF    Exit 0 if the reference is valid
                       mcp-spike token-delete REF   Delete the token from the Keychain
                       mcp-spike render OUT.png     Write the fake screenshot for a run (ZYDIVE_SPIKE_RUN_DIR)
                Options: --lang en|zh-Hans
                """, """
                用法：mcp-spike [serve]             在标准输入输出上运行 MCP 服务
                      mcp-spike token-create [--ttl 秒数]
                                                    在钥匙串里创建一次性令牌，只输出引用
                      mcp-spike token-check 引用    引用有效时退出码为 0
                      mcp-spike token-delete 引用   从钥匙串删除令牌
                      mcp-spike render 输出.png     写出本次运行的测试截图（ZYDIVE_SPIKE_RUN_DIR）
                选项：--lang en|zh-Hans
                """),
            "token_failed": ("Could not create the token in the Keychain.", "无法在钥匙串中创建令牌。"),
            "token_deleted": ("Token deleted.", "令牌已删除。"),
            "token_delete_failed": ("Could not delete the token.", "无法删除令牌。"),
            "render_failed": ("Could not render the image.", "无法生成图片。"),
            "rendered": ("Wrote", "已写入"),
        ]
        guard let pair = table[key] else { return key }
        return chinese ? pair.1 : pair.0
    }
}

func stderrPrint(_ s: String) {
    FileHandle.standardError.write(Data((s + "\n").utf8))
}

var args = Array(CommandLine.arguments.dropFirst())
let env = ProcessInfo.processInfo.environment
L10n.chinese = (env["ZYDIVE_LANG"] ?? "").lowercased().hasPrefix("zh")
if let i = args.firstIndex(of: "--lang"), i + 1 < args.count {
    L10n.chinese = args[i + 1].lowercased().hasPrefix("zh")
    args.removeSubrange(i...(i + 1))
}
// `--tag X` only makes the process easy to find (pgrep) for leftover checks.
if let i = args.firstIndex(of: "--tag"), i + 1 < args.count {
    args.removeSubrange(i...(i + 1))
}

switch args.first ?? "serve" {
case "serve":
    let log = RunLog(runDir: RunLog.defaultRunDir())
    let server = MCPServer(log: log, tools: Tools(log: log, environment: env))
    server.run()

case "token-create":
    var ttl = 900
    if let i = args.firstIndex(of: "--ttl"), i + 1 < args.count, let v = Int(args[i + 1]) { ttl = v }
    switch TokenStore.create(ttlSeconds: ttl) {
    case .success(let ref): print(ref)
    case .failure(let err):
        stderrPrint("\(L10n.t("token_failed")) (\((err as NSError).code))")
        exit(1)
    }

case "token-check":
    let status = TokenStore.check(reference: args.count > 1 ? args[1] : nil)
    print(status.rawValue)
    exit(status == .ok ? 0 : 1)

case "token-delete":
    guard args.count > 1, TokenStore.delete(reference: args[1]) else {
        stderrPrint(L10n.t("token_delete_failed"))
        exit(1)
    }
    stderrPrint(L10n.t("token_deleted"))

case "render":
    guard args.count > 1 else { stderrPrint(L10n.t("usage")); exit(2) }
    let log = RunLog(runDir: RunLog.defaultRunDir())
    let screen = FakeScreen.forRun(log.runDir)
    guard let png = screen.renderPNG() else { stderrPrint(L10n.t("render_failed")); exit(1) }
    do { try png.write(to: URL(fileURLWithPath: args[1])) } catch { stderrPrint(L10n.t("render_failed")); exit(1) }
    stderrPrint("\(L10n.t("rendered")) \(args[1])")

case "-h", "--help", "help":
    print(L10n.t("usage"))

default:
    stderrPrint(L10n.t("usage"))
    exit(2)
}
