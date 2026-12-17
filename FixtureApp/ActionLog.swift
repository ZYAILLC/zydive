import AppKit

/// Appends every action to a JSON-lines file so tests can check what
/// happened in the app.
///
/// The path comes from `ZY_FIXTURE_LOG`; without it the log goes to
/// `~/Library/Application Support/<data folder>/fixture/actions.jsonl`, where
/// the data folder name is the app's `ZYDataDirectoryName` Info.plist value.
/// Each line is one object with `seq`, `time` (seconds since launch),
/// `kind`, `lang` and kind-specific fields. Password fields only ever log a
/// length, never their text.
@MainActor
final class ActionLog {
    static let shared = ActionLog()

    let url: URL
    private var handle: FileHandle?
    private var seq = 0
    private let started = Date()

    private init() {
        let env = ProcessInfo.processInfo.environment
        if let path = env["ZY_FIXTURE_LOG"], !path.isEmpty {
            url = URL(filePath: (path as NSString).expandingTildeInPath)
        } else {
            let folder = Bundle.main.object(forInfoDictionaryKey: "ZYDataDirectoryName") as? String ?? "FixtureApp"
            url = FileManager.default.homeDirectoryForCurrentUser
                .appending(path: "Library/Application Support/\(folder)/fixture/actions.jsonl")
        }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil)
            }
            let h = try FileHandle(forWritingTo: url)
            try h.seekToEnd()
            handle = h
        } catch {
            FileHandle.standardError.write(Data("FixtureApp: cannot open log \(url.path): \(error)\n".utf8))
        }
    }

    /// Writes one entry. `fields` hold strings, numbers, booleans and arrays
    /// or dictionaries of those.
    func record(_ kind: String, _ fields: [String: Any] = [:]) {
        seq += 1
        var entry = fields
        entry["seq"] = seq
        // Milliseconds precision, written as a short decimal (not 0.20100000000000001).
        entry["time"] = NSDecimalNumber(string: String(format: "%.3f", Date().timeIntervalSince(started)))
        entry["kind"] = kind
        entry["lang"] = FixtureStrings.shared.language.rawValue
        guard JSONSerialization.isValidJSONObject(entry),
            var data = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys, .withoutEscapingSlashes])
        else {
            FileHandle.standardError.write(Data("FixtureApp: entry \(kind) is not JSON\n".utf8))
            return
        }
        data.append(0x0A)
        try? handle?.write(contentsOf: data)
    }
}

/// Shorthand for `ActionLog.shared.record`.
@MainActor func logAction(_ kind: String, _ fields: [String: Any] = [:]) {
    ActionLog.shared.record(kind, fields)
}
