import Foundation
import Testing

@testable import AppCore

/// "Export diagnostics": what goes in, and that keys, tokens, addresses
/// and personal settings stay out.
@Suite struct DiagnosticsReportTests {
    static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(
            path: "zdiag-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func theReportHasTheVersionTheSettingsAndTheNewestLogLines() throws {
        var s = AppSettings()
        s.customInstructions = "Always sign as Mira Lindqvist"
        s.taskModel = ModelChoice(vendor: "custom-1a2b3c4d", model: "lab", endpoint: "https://llm.internal.example/v1")
        s.judgeModel = ModelChoice(vendor: "openai", model: "gpt-5.2")
        s.customEndpoints = [CustomEndpoint(address: "https://llm.internal.example/v1", name: "Lab")]
        s.agyPath = "/Users/mira/bin/agy"
        s.neverLookApps = ["com.agilebits.onepassword7"]
        let text = DiagnosticsReport.build(
            .init(appVersion: "0.1.0 (1)", system: "macOS 27.2", settings: s, date: Date(timeIntervalSince1970: 0)),
            logLines: [#"{"kind":"task_state","state":"working"}"#])
        #expect(text.contains("Version: 0.1.0 (1)"))
        #expect(text.contains("System: macOS 27.2"))
        #expect(text.contains("task model: custom server"))
        #expect(text.contains("quick checks: openai gpt-5.2"))
        #expect(text.contains("custom instructions: set"))
        #expect(text.contains(#""state":"working""#))
        for secret in ["Mira", "llm.internal.example", "/Users/mira", "onepassword", "Lab"] {
            #expect(!text.contains(secret), "\(secret) stays out")
        }
    }

    @Test func keysTokensAndAddressesInALogLineAreScrubbed() {
        let line =
            #"{"kind":"error","detail":"sk-proj-ABCDEFGH12345678 Bearer abc.def.ghi zyd_0123456789abcdef "#
            + #"mira@example.com https://api.example.com/v1?key=1 AIzaSyA1234567890abcdefghijk eyJhbGciOi.eyJzdWIi.sig"}"#
        let out = DiagnosticsReport.scrub(line)
        for secret in [
            "sk-proj-ABCDEFGH", "abc.def.ghi", "zyd_0123456789", "mira@example.com", "api.example.com", "AIzaSyA",
            "eyJhbGciOi",
        ] {
            #expect(!out.contains(secret), "\(secret) is scrubbed: \(out)")
        }
        #expect(out.contains(#""kind":"error""#), "the rest stays readable")
    }

    @Test func onlyTheNewestPartOfTheLogGoesIn() throws {
        let dir = try Self.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let old = dir.appending(path: "log-1.jsonl")
        let new = dir.appending(path: "log-2.jsonl")
        try Data((0..<50).map { "old \($0)\n" }.joined().utf8).write(to: old)
        try Data((0..<50).map { "new \($0)\n" }.joined().utf8).write(to: new)
        try Data("not a log\n".utf8).write(to: dir.appending(path: "notes.txt"))
        #expect(DiagnosticsReport.logFiles(in: dir) == [old, new])
        let all = DiagnosticsReport.logLines([old, new])
        #expect(all.first == "old 0")
        #expect(all.last == "new 49")
        #expect(all.count == 100)
        let some = DiagnosticsReport.logLines([old, new], maxBytes: 70)
        #expect(some.last == "new 49")
        #expect(some.count == 10, "\(some)")
        #expect(some.allSatisfy { $0.hasPrefix("new") })
    }
}
