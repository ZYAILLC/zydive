import Foundation

/// Append-only JSONL logs for one spike run.
///
/// - `calls.jsonl`: one line per JSON-RPC message in or out, with timestamps
///   and latency. Never contains tokens or image bytes.
/// - `results.jsonl`: what the fake screen showed (including the random code)
///   and which clicks were recorded. This file lives outside the agy workspace
///   and must never be returned to the model.
final class RunLog: @unchecked Sendable {
    let runDir: URL
    private let lock = NSLock()
    private let start = ContinuousClock.now
    private let calls: FileHandle?
    private let results: FileHandle?
    private let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    init(runDir: URL) {
        self.runDir = runDir
        let fm = FileManager.default
        try? fm.createDirectory(at: runDir, withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        calls = RunLog.openAppend(runDir.appendingPathComponent("calls.jsonl"))
        results = RunLog.openAppend(runDir.appendingPathComponent("results.jsonl"))
    }

    private static func openAppend(_ url: URL) -> FileHandle? {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        let h = try? FileHandle(forWritingTo: url)
        _ = try? h?.seekToEnd()
        return h
    }

    /// Milliseconds since this process started (monotonic).
    func monoMs() -> Double {
        let d = ContinuousClock.now - start
        let (s, atto) = d.components
        return Double(s) * 1000 + Double(atto) / 1e15
    }

    func call(_ fields: [String: JSONValue]) { write(fields, to: calls) }
    func result(_ fields: [String: JSONValue]) { write(fields, to: results) }

    private func write(_ fields: [String: JSONValue], to handle: FileHandle?) {
        guard let handle else { return }
        lock.lock()
        defer { lock.unlock() }
        var f = fields
        f["ts"] = .string(iso.string(from: Date()))
        f["t_ms"] = .double((monoMs() * 1000).rounded() / 1000)
        f["pid"] = .int(Int64(getpid()))
        try? handle.write(contentsOf: JSONValue.object(f).encodedLine())
    }

    static func defaultRunDir() -> URL {
        if let env = ProcessInfo.processInfo.environment["ZYDIVE_SPIKE_RUN_DIR"], !env.isEmpty {
            return URL(fileURLWithPath: env, isDirectory: true)
        }
        let base = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/zydive-dev/mcp-spike-runs", isDirectory: true)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        return base.appendingPathComponent("\(stamp)-\(getpid())", isDirectory: true)
    }
}
