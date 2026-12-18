import AppCore
import CryptoKit
import Foundation
import TestSupport
import Testing

@testable import AgentHost

/// A temporary home folder with a fake `agy` (the test double in
/// `fixtures/agy/fake_agy.py`, behind a small shell wrapper named `agy`)
/// and the two agy settings files a user may have, filled with known bytes.
/// Everything lives in a temporary folder; nothing of the real home is
/// read or written.
final class FakeAgyHome: @unchecked Sendable {
    let root: URL
    let home: URL
    let agy: String
    let relay: String
    let record: URL
    let scenarioFile: URL

    static let settingsBytes = Data("{\n  \"model\": \"user-choice\",\n  \"permissions\": {\"allow\": []}\n}\n".utf8)
    static let mcpConfigBytes = Data("{\"mcpServers\": {\"users-own\": {\"command\": \"/usr/bin/true\"}}}\n".utf8)

    /// - Parameter userFiles: whether the two agy settings files exist.
    init(userFiles: Bool = true) throws {
        root = FileManager.default.temporaryDirectory.appending(
            path: "zagy-\(UUID().uuidString.prefix(8).lowercased())", directoryHint: .isDirectory)
        home = root.appending(path: "home", directoryHint: .isDirectory)
        let bin = root.appending(path: "bin", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: home.appending(path: ".gemini/antigravity-cli"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appending(path: ".gemini/config"), withIntermediateDirectories: true)
        if userFiles {
            try Self.settingsBytes.write(to: home.appending(path: ".gemini/antigravity-cli/settings.json"))
            try Self.mcpConfigBytes.write(to: home.appending(path: ".gemini/config/mcp_config.json"))
        }

        let script = try Fixtures.url("agy/fake_agy.py", in: .module).path(percentEncoded: false)
        relay = try Fixtures.url("agy/fake_mcp_relay.py", in: .module).path(percentEncoded: false)
        agy = bin.appending(path: "agy").path(percentEncoded: false)
        let wrapper = "#!/bin/sh\nexec /usr/bin/python3 -I '\(script)' \"$@\"\n"
        try Data(wrapper.utf8).write(to: URL(filePath: agy))
        chmod(agy, 0o755)
        record = root.appending(path: "record.jsonl")
        scenarioFile = root.appending(path: "scenario.json")
    }

    /// The user's agy settings (`~/.gemini/antigravity-cli/settings.json`), here in the temporary home.
    var settingsFile: URL { home.appending(path: ".gemini/antigravity-cli/settings.json") }
    /// The user's global MCP configuration (`~/.gemini/config/mcp_config.json`).
    var userMCPConfigFile: URL { home.appending(path: ".gemini/config/mcp_config.json") }
    var dataDirectory: URL { Brand.dataDirectory(home: home) }

    /// SHA-256 of the two settings files of this temporary home; nil for a missing file.
    struct Digests: Hashable {
        let settings: String?
        let mcpConfig: String?
    }

    func userFileDigests() throws -> Digests {
        func digest(_ url: URL) throws -> String? {
            guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return nil }
            return SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
        }
        return Digests(settings: try digest(settingsFile), mcpConfig: try digest(userMCPConfigFile))
    }

    func scenario(_ object: [String: Any]) throws {
        try JSONSerialization.data(withJSONObject: object).write(to: scenarioFile)
    }

    /// What the fake agy recorded, in order.
    var records: [[String: Any]] {
        guard let data = try? Data(contentsOf: record) else { return [] }
        return data.split(separator: 0x0A).compactMap { try? JSONSerialization.jsonObject(with: Data($0)) as? [String: Any] }
    }

    func records(_ kind: String) -> [[String: Any]] { records.filter { $0["kind"] as? String == kind } }

    /// agy's environment for a run: the temporary home, the scenario, and
    /// variables of this app that must not reach agy.
    var environment: [String: String] {
        [
            "HOME": home.path(percentEncoded: false), "PATH": "/usr/bin:/bin",
            "FAKE_AGY_SCENARIO": scenarioFile.path(percentEncoded: false),
            "FAKE_AGY_RECORD": record.path(percentEncoded: false),
            MCPProtocol.tokenVariable: "zyd_must_not_reach_agy", "\(Brand.slug.uppercased())_OTHER": "x",
        ]
    }

    func options(rig: MCPRig, imagesShown: Bool = true) -> AgyHost.Options {
        AgyHost.Options(
            dataDirectory: dataDirectory,
            helper: AgyHelper(command: "/usr/bin/python3", arguments: ["-I", relay, "--socket", rig.socketPath]),
            imagesShown: imagesShown, stopGrace: 0.3, exitWait: 5, environment: environment)
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

/// The user in the island, answering every confirmation with Allow (and
/// counting them) until cancelled.
func allowEverything(_ rig: MCPRig) -> Task<Void, Never> {
    Task {
        while !Task.isCancelled {
            if rig.users.waitingCount > 0 {
                for request in rig.events.confirms { rig.users.resolve(request.id, .allow) }
            }
            try? await Task.sleep(for: .milliseconds(2))
        }
    }
}

/// Whether a process with this pid still runs (zombies count as ended).
func isRunning(_ pid: pid_t) -> Bool {
    guard let e = ProcessTree.entry(pid) else { return false }
    return !e.zombie
}

/// Waits (polls, at most `seconds`) until none of `pids` runs; returns those still running.
func stillRunning(_ pids: [pid_t], seconds: Double = 5) async -> [pid_t] {
    _ = await realTimeUntil(seconds: seconds) { !pids.contains(where: isRunning) }
    return pids.filter(isRunning)
}

/// Every event of a run, collected in the background.
final class RunEvents: @unchecked Sendable {
    private let state = Locked<[AgyRunEvent]>([])
    private var task: Task<Void, Never>?

    init(_ run: AgyRun) {
        let state = self.state
        task = Task {
            for await e in run.events { state.withLock { $0.append(e) } }
        }
    }

    var all: [AgyRunEvent] { state.withLock { $0 } }

    func waitFor(seconds: Double = 10, _ match: @escaping (AgyRunEvent) -> Bool) async -> Bool {
        await realTimeUntil(seconds: seconds) { self.all.contains(where: match) }
    }
}
