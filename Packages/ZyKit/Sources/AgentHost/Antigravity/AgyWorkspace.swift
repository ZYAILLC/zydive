import AppCore
import Foundation
import Security

/// The folder agy runs in: `<data folder>/agy-workspace/`, never one of the
/// user's projects. Only these files are written, all private (folders
/// 0700, files 0600):
///
/// - `.agents/mcp_config.json`: this app's MCP server for the run, under a
///   name fixed per installation (`zydive-<id>`, so agy's own cache does not
///   grow by one folder per run). The helper's token is the run's one-time
///   admission reference (`HostedAccess`), useless outside the run.
///   Removed when the run ends.
/// - `.agents/agents/zydive.md`: the custom agent (system prompt,
///   `excludeDefaultComponents: true`).
///
/// Nothing under `~/.gemini` is read or written: agy's own settings stay
/// as the user left them. The run's permissions go in `--settings`, which
/// applies to that run only.
struct AgyWorkspace: Sendable {
    /// `<data folder>/agy-workspace`.
    let directory: URL
    /// `<data folder>/agy-server-id`: the per-installation part of the server name.
    let serverIDFile: URL

    init(dataDirectory: URL) {
        directory = dataDirectory.appending(path: "agy-workspace", directoryHint: .isDirectory)
        serverIDFile = dataDirectory.appending(path: "agy-server-id", directoryHint: .notDirectory)
    }

    var agentsDirectory: URL { directory.appending(path: ".agents", directoryHint: .isDirectory) }
    var mcpConfig: URL { agentsDirectory.appending(path: "mcp_config.json", directoryHint: .notDirectory) }
    var agentFile: URL {
        agentsDirectory.appending(path: "agents/\(AgyLaunch.agentName).md", directoryHint: .notDirectory)
    }

    /// `zydive-<12 hex digits>`, the same for every run of this installation.
    func serverName() throws -> String {
        if let data = try SecureFiles.read(serverIDFile), let id = String(data: data, encoding: .utf8),
            id.count == 12, id.allSatisfy(\.isHexDigit)
        {
            return "\(Brand.slug)-\(id)"
        }
        var bytes = [UInt8](repeating: 0, count: 6)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw AgyFailure.workspace
        }
        let id = bytes.map { String(format: "%02x", $0) }.joined()
        try SecureFiles.prepareDirectory(serverIDFile.deletingLastPathComponent())
        try SecureFiles.writeAtomically(Data(id.utf8), to: serverIDFile)
        return "\(Brand.slug)-\(id)"
    }

    /// Writes the run's two files.
    func write(server: String, helper: AgyHelper, reference: String, toolTimeout: Int, imagesShown: Bool) throws {
        try SecureFiles.prepareDirectory(directory.deletingLastPathComponent())
        try SecureFiles.prepareDirectory(directory)
        try SecureFiles.prepareDirectory(agentsDirectory)
        try SecureFiles.prepareDirectory(agentFile.deletingLastPathComponent())
        let config = AgyLaunch.mcpConfig(
            server: server, helper: helper, reference: reference, toolTimeout: toolTimeout)
        try SecureFiles.writeAtomically(try AgyLaunch.encode(config, pretty: true), to: mcpConfig)
        try SecureFiles.writeAtomically(Data(AgyLaunch.agentFile(imagesShown: imagesShown).utf8), to: agentFile)
    }

    /// Removes the run's MCP configuration (the agent file holds nothing of
    /// the run and stays).
    func removeRunFiles() {
        var st = stat()
        let path = mcpConfig.path(percentEncoded: false)
        if lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG { unlink(path) }
    }
}
