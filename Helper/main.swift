import AgentHost
import AppCore
import Foundation

// The MCP helper that other AI tools start (stdio transport). It relays
// messages to the running app over its local socket, with the access token
// from the environment (`MCPProtocol.tokenVariable`); the app performs every
// check. It never starts the app.
// Messages are English unless `--lang zh-Hans` is passed.

signal(SIGPIPE, SIG_IGN)

let chinese = zip(CommandLine.arguments, CommandLine.arguments.dropFirst())
    .contains { $0 == "--lang" && AppLanguage(storedValue: $1) == .simplifiedChinese }

let relay = MCPRelay(
    socketPath: MCPHost.defaultSocketURL().path(percentEncoded: false),
    token: ProcessInfo.processInfo.environment[MCPProtocol.tokenVariable],
    language: chinese ? .simplifiedChinese : .english)
exit(relay.run(input: STDIN_FILENO, output: STDOUT_FILENO))
