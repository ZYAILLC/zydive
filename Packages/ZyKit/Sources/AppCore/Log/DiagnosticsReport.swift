import Foundation

/// "Export diagnostics" in About: one plain-text file the user reads in
/// full before saving it, and sends to whomever they choose.
///
/// It holds the app's version and the system's, which settings are on
/// (no custom instructions, no addresses, no list of apps, no agreements),
/// and the newest part of the local log. The log already leaves out typed
/// text, element names, requests, replies, addresses, keys and tokens; as a
/// second guard every log line is scrubbed again here (`scrub`) for
/// anything that looks like a key, a token, an e-mail address or a web
/// address. Nothing is sent anywhere by the app.
public enum DiagnosticsReport {
    /// The newest part of the log that goes in, in bytes.
    public static let maxLogBytes = 512 * 1024

    public struct Facts: Sendable {
        public var appVersion: String
        public var system: String
        public var settings: AppSettings
        public var date: Date

        public init(appVersion: String, system: String, settings: AppSettings, date: Date = Date()) {
            self.appVersion = appVersion
            self.system = system
            self.settings = settings
            self.date = date
        }
    }

    /// The report: a header, the settings summary, then the log lines.
    public static func build(_ facts: Facts, logLines: [String]) -> String {
        var out: [String] = []
        out.append("\(Brand.appName) diagnostics")
        out.append("Created: \(ISO8601DateFormatter().string(from: facts.date))")
        out.append("Version: \(facts.appVersion)")
        out.append("System: \(facts.system)")
        out.append("")
        out.append("Settings")
        out.append(contentsOf: settingsSummary(facts.settings).map { "  \($0)" })
        out.append("")
        out.append("Log (newest \(logLines.count) lines)")
        out.append(contentsOf: logLines.map(scrub))
        return out.joined(separator: "\n") + "\n"
    }

    /// Which settings are on, without anything personal: no instructions,
    /// addresses, app lists, agreements or paths.
    public static func settingsSummary(_ s: AppSettings) -> [String] {
        func model(_ c: ModelChoice?) -> String {
            guard let c else { return "none" }
            // A server the user entered is named only as such.
            if c.endpoint != nil || c.vendor.hasPrefix("custom-") { return "custom server" }
            return "\(c.vendor) \(c.model)"
        }
        return [
            "language: \(s.language.rawValue)",
            "appearance: \(s.appearance.rawValue)",
            "default mode: \(s.defaultMode.rawValue)",
            "ask me first: \(s.askMeFirst ? "on" : "off")",
            "judge decides: \(s.judgeDecides ? "on" : "off")",
            "confirmation wait: \(s.confirmWaitSeconds) s",
            "takeover allowed: \(s.allowTakeover ? "yes" : "no")",
            "takeover sensitivity: \(s.takeoverSensitivity.rawValue)",
            "share scope: \(s.shareScope == .screen ? "screen" : "one app")",
            "never-look apps: \(s.neverLookApps.map { "\($0.count) chosen" } ?? "defaults")",
            "other AI tools: \(s.otherAIToolsEnabled ? "on" : "off")",
            "task model: \(model(s.taskModel))",
            "quick checks: \(s.judgeModel == nil ? "same as tasks" : model(s.judgeModel))",
            "custom servers: \(s.customEndpoints.count)",
            "agy path set: \(s.agyPath == nil ? "no" : "yes")",
            "memory: \(s.memoryEnabled ? "on" : "off")",
            "custom instructions: \(s.customInstructions.isEmpty ? "none" : "set")",
            "history kept: \(s.historyRetention.rawValue)",
            "read answers aloud: \(s.voice.readAnswersAloud ? "on" : "off")",
            "microphone: \(s.voice.microphoneUID == nil ? "system default" : "chosen")",
            "prompt sounds: \(s.voice.sounds ? "on" : "off")",
        ]
    }

    /// The log files in `directory` (`FileLog`'s `log-<UTC time>.jsonl`),
    /// oldest first.
    public static func logFiles(in directory: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
        return names.filter { $0.hasPrefix("log-") && $0.hasSuffix(".jsonl") }.sorted()
            .map { directory.appending(path: $0, directoryHint: .notDirectory) }
    }

    /// The newest lines of `files` (oldest file first), at most `maxBytes`
    /// together. A line cut by the limit is left out.
    public static func logLines(_ files: [URL], maxBytes: Int = maxLogBytes) -> [String] {
        var lines: [String] = []
        var budget = maxBytes
        for file in files.reversed() {
            guard budget > 0, let data = try? Data(contentsOf: file) else { continue }
            let text = String(decoding: data, as: UTF8.self)
            for line in text.split(separator: "\n", omittingEmptySubsequences: true).reversed() {
                let size = line.utf8.count + 1
                if size > budget {
                    budget = 0
                    break
                }
                budget -= size
                lines.append(String(line))
            }
        }
        return lines.reversed()
    }

    private static let patterns: [(NSRegularExpression, String)] = [
        // Keys and tokens of the vendors and of this app.
        (#"(?i)\b(sk|rk|pk|zyd|zyh|xai|gsk|key|tok)[-_][A-Za-z0-9_\-]{8,}"#, "[key]"),
        (#"(?i)\bbearer\s+[A-Za-z0-9._\-]+"#, "Bearer [key]"),
        (#"\bAIza[0-9A-Za-z_\-]{20,}"#, "[key]"),
        (#"\beyJ[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+(\.[A-Za-z0-9_\-]+)?"#, "[token]"),
        (#"(?i)[A-Z0-9._%+\-]+@[A-Z0-9.\-]+\.[A-Z]{2,}"#, "[e-mail]"),
        (#"(?i)\b[a-z][a-z0-9+.\-]*://[^\s"']+"#, "[address]"),
        // Long runs of letters and digits that may be secrets.
        (#"\b[A-Za-z0-9_\-]{40,}\b"#, "[long value]"),
    ].compactMap { pattern, replacement in
        (try? NSRegularExpression(pattern: pattern)).map { ($0, replacement) }
    }

    /// `line` with anything that looks like a key, a token, an e-mail
    /// address or a web address replaced.
    public static func scrub(_ line: String) -> String {
        var out = line
        for (regex, replacement) in patterns {
            let range = NSRange(out.startIndex..., in: out)
            out = regex.stringByReplacingMatches(
                in: out, range: range, withTemplate: NSRegularExpression.escapedTemplate(for: replacement))
        }
        return out
    }
}
