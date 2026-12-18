import Foundation
import Synchronization
import Testing

@testable import AppCore

/// A wall clock the test moves by hand.
final class WallClock: Sendable {
    private let time: Mutex<Date>

    init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) { time = Mutex(start) }

    var now: Date { time.withLock { $0 } }
    func advance(days: Double = 0, seconds: Double = 0) { time.withLock { $0 += days * 86_400 + seconds } }
    var reader: @Sendable () -> Date { { [self] in self.now } }
}

/// Every line of every log file in `folder`, parsed.
func logLines(in folder: URL) throws -> [[String: Any]] {
    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).sorted()
    var out: [[String: Any]] = []
    for name in names where name.hasSuffix(".jsonl") {
        let text = try String(contentsOf: folder.appending(path: name), encoding: .utf8)
        for line in text.split(separator: "\n") {
            out.append(try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]))
        }
    }
    return out
}

@Suite struct LogSafetyTests {
    @Test func identifiersModelNamesAndNumbersAreKept() {
        for safe in [
            "click", "el_type", "stale_target", "gpt-4o", "gpt-5.2", "claude-opus-4-5", "gemini-3-pro-preview", "o3",
            "zh-Hans", "1234", "judge:canvas_round", "fast_lane", "model_failed", "dryRun", "Finder",
        ] {
            #expect(LogSafety.code(safe) == safe, "\(safe)")
        }
    }

    @Test func textAddressesKeysAndTokensAreDropped() {
        for unsafe in [
            "hello world",  // a sentence
            "Reply to Ann",
            "https://example.com/cb?id_token_hint=abc",  // an address
            "example.com/path",
            "/Users/someone/Documents",  // a path
            "sk-zydive-fake-9f8Q2xLmT4vB7nW1cK5eR3tY",  // an API key
            "sk-proj-abcdefghijklmnop",
            "AIzaSyD4kq8f7aB3cD9eF1gH2iJ3kL4mN5oP6qR",
            "eyJhbGciOiJSUzI1NiJ9.eyJzdWIiOiIxIn0.sig",  // a JWT
            "Bearer abc",
            "ghp_16C7e42F292c6912E7710c838347Ae178B4a",
            "9f8Q2xLmT4vB7nW1cK5eR3tYuI0oP2aZ",  // a random token
            "abcdefghijklmnopqrstuvwxyzabcdef",  // too long a word
            "AbCdEfGhIjKl",  // too many capitals
            "4111111111111111",  // a card number
            "密码", "打开浏览器",  // not ASCII
            "\"quoted\"", "a,b", "back\\slash", "", String(repeating: "a", count: 65),
        ] {
            #expect(LogSafety.code(unsafe) == LogValue.redacted, "\(unsafe)")
        }
    }

    @Test func decisionSourcesKeepOnlyTheirLeadingNames() {
        #expect(LogSafety.decisionSource("fast_lane: focuses text field \"Secret plan\"") == "fast_lane")
        #expect(LogSafety.decisionSource("judge:canvas_round") == "judge:canvas_round")
        #expect(LogSafety.decisionSource("in_order:typed_line:starts_agent") == "in_order:typed_line:starts_agent")
        #expect(LogSafety.decisionSource("typed_line:the line has rm -rf") == "typed_line")
        #expect(LogSafety.decisionSource("Ask: \"Send\"") == LogValue.redacted)
    }

    @Test func anEntryIsOneJSONLineWithCheckedNamesAndValues() throws {
        let entry = LogEntry(
            time: Date(timeIntervalSince1970: 1_800_000_000.125), kind: "command",
            fields: [
                "verb": .code("type"), "length": .length(of: "héllo 世界"), "ok": .bool(true), "ms": .ms(0.1234),
                "ratio": .double(0.5), "Bad Name": .code("x"), "kind": .code("spoof"), "text": .code("typed words"),
            ])
        let line = entry.line
        #expect(line.hasSuffix("}\n"))
        #expect(line.filter { $0 == "\n" }.count == 1)
        let json = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        #expect(json["t"] as? String == "2027-01-15T08:00:00.125Z")
        #expect(json["kind"] as? String == "command")
        #expect(json["verb"] as? String == "type")
        #expect(json["length"] as? Int == 8)
        #expect(json["ok"] as? Bool == true)
        #expect(json["ms"] as? Int == 123)
        #expect(json["text"] as? String == LogValue.redacted)
        #expect(json["Bad Name"] == nil)
        #expect(json.count == 8)
        #expect(LogEntry(time: Date(), kind: "Not a kind!").line.contains("\"kind\":\"redacted\""))
    }

    @Test func typedTextIsLoggedOnlyAsItsLength() async throws {
        let sink = MemoryLogSink()
        let log = AppLog(sink: sink)
        await log.command(.type("my password is hunter2"), ok: true, failure: nil, seconds: 0.05)
        let ref = ElementRef(number: 4, table: "t1")
        await log.command(.typeElement(ref, text: "Dear Ann"), ok: false, failure: .staleTarget, seconds: nil)
        await log.command(.open("https://example.com/?q=secret"), ok: true, failure: nil, seconds: nil)
        let entries = sink.entries
        #expect(entries.count == 3)
        #expect(entries[0].fields == ["verb": .code("type"), "length": .int(22), "ok": .bool(true), "ms": .int(50)])
        #expect(
            entries[1].fields == [
                "verb": .code("el_type"), "element": .int(4), "length": .int(8), "ok": .bool(false),
                "failure": .code("stale_target"),
            ])
        #expect(entries[2].fields == ["verb": .code("open"), "ok": .bool(true)])
        let all = entries.map(\.line).joined()
        for secret in ["hunter2", "Dear Ann", "example.com", "secret"] { #expect(!all.contains(secret)) }
    }

    @Test func modelCallsLogNameUsageAndErrorCode() async throws {
        let sink = MemoryLogSink()
        await AppLog(sink: sink).modelCall(
            ModelInfo(vendor: "openai", model: "gpt-5.2", displayName: "GPT", seesImages: true, coordinates: .pixels),
            usage: TokenUsage(input: 1200, output: 80, cachedInput: 1000), seconds: 1.5, error: "rate_limited")
        let json = try #require(
            try JSONSerialization.jsonObject(with: Data(sink.entries[0].line.utf8)) as? [String: Any])
        #expect(json["model"] as? String == "gpt-5.2")
        #expect(json["vendor"] as? String == "openai")
        #expect(json["input_tokens"] as? Int == 1200)
        #expect(json["output_tokens"] as? Int == 80)
        #expect(json["cached_tokens"] as? Int == 1000)
        #expect(json["ms"] as? Int == 1500)
        #expect(json["error"] as? String == "rate_limited")
    }
}

/// Entries in memory, for tests.
final class MemoryLogSink: LogSink {
    private let state = Mutex<[LogEntry]>([])
    var entries: [LogEntry] { state.withLock { $0 } }
    func write(_ entry: LogEntry) async { state.withLock { $0.append(entry) } }
}

@Suite struct FileLogTests {
    @Test func entriesGoToPrivateJSONLineFiles() async throws {
        let tmp = TempFolder()
        defer { tmp.cleanUp() }
        let folder = tmp.sub("Logs/app")
        let clock = WallClock()
        let log = FileLog(directory: folder, now: clock.reader)
        let app = AppLog(sink: log, now: clock.reader)
        await app.state(.working)
        await app.error("network", area: "planner")
        await log.close()
        #expect(mode(folder) == 0o700)
        let files = await log.files()
        #expect(files.count == 1)
        #expect(files.allSatisfy { mode($0) == 0o600 })
        #expect(files[0].lastPathComponent == "log-20270115T080000Z.jsonl")
        let lines = try logLines(in: folder)
        #expect(lines.map { $0["kind"] as? String } == ["state", "error"])
        #expect(lines[0]["state"] as? String == "working")
        #expect(lines[1]["code"] as? String == "network")
        #expect(await log.droppedEntries == 0)
    }

    @Test func theTotalStaysUnderTheCapByDroppingTheOldestFiles() async throws {
        let tmp = TempFolder()
        defer { tmp.cleanUp() }
        let clock = WallClock()
        let limits = LogLimits(maxAge: 7 * 86_400, maxTotalBytes: 2_000, maxFileBytes: 500)
        let log = FileLog(directory: tmp.url, limits: limits, now: clock.reader)
        for i in 0..<200 {
            clock.advance(seconds: 1)
            await log.write(LogEntry(time: clock.now, kind: "tick", fields: ["n": .int(i)]))
        }
        let files = await log.files()
        let sizes = files.map { (try? FileManager.default.attributesOfItem(atPath: $0.path(percentEncoded: false))[.size] as? Int) ?? 0 }
        #expect(sizes.reduce(0, +) <= limits.maxTotalBytes)
        #expect(sizes.allSatisfy { $0 <= limits.maxFileBytes })
        #expect(files.count > 1)
        let numbers = try logLines(in: tmp.url).compactMap { $0["n"] as? Int }
        #expect(numbers.last == 199, "the newest entry is kept")
        #expect(numbers.first.map { $0 > 0 } == true, "the oldest entries are gone")
        #expect(numbers == Array(numbers.sorted()), "nothing out of order")
    }

    @Test func filesOlderThanSevenDaysAreDeletedAlsoAfterARestart() async throws {
        let tmp = TempFolder()
        defer { tmp.cleanUp() }
        let clock = WallClock()
        let first = FileLog(directory: tmp.url, now: clock.reader)
        await first.write(LogEntry(time: clock.now, kind: "day_zero"))
        await first.close()

        clock.advance(days: 3)
        let second = FileLog(directory: tmp.url, now: clock.reader)
        await second.write(LogEntry(time: clock.now, kind: "day_three"))
        #expect(await second.files().count == 2)

        // A foreign file in the folder is left alone.
        let foreign = tmp.url.appending(path: "notes.txt")
        FileManager.default.createFile(atPath: foreign.path(percentEncoded: false), contents: Data("x".utf8))

        clock.advance(days: 4, seconds: 60)  // day zero's file is now 7 days and a minute old
        await second.write(LogEntry(time: clock.now, kind: "day_seven"))
        let kinds = try logLines(in: tmp.url).compactMap { $0["kind"] as? String }
        #expect(kinds == ["day_three", "day_seven"])
        #expect(FileManager.default.fileExists(atPath: foreign.path(percentEncoded: false)))

        // After a restart, old files from before are pruned the same way.
        await second.close()
        clock.advance(days: 8)
        let third = FileLog(directory: tmp.url, now: clock.reader)
        await third.write(LogEntry(time: clock.now, kind: "later"))
        #expect(try logLines(in: tmp.url).compactMap { $0["kind"] as? String } == ["later"])
    }

    @Test func aNewFileStartsEachUTCDay() async throws {
        let tmp = TempFolder()
        defer { tmp.cleanUp() }
        // 2027-01-15T23:59:30Z
        let clock = WallClock(Date(timeIntervalSince1970: 1_800_057_570))
        let log = FileLog(directory: tmp.url, now: clock.reader)
        await log.write(LogEntry(time: clock.now, kind: "before"))
        clock.advance(seconds: 60)
        await log.write(LogEntry(time: clock.now, kind: "after"))
        let names = await log.files().map(\.lastPathComponent)
        #expect(names == ["log-20270115T235930Z.jsonl", "log-20270116T000030Z.jsonl"])
    }

    @Test func aLogThatCannotBeWrittenIsSkippedWithoutFailing() async throws {
        let tmp = TempFolder()
        defer { tmp.cleanUp() }
        // A file where the log folder should be.
        let blocked = tmp.sub("blocked")
        FileManager.default.createFile(atPath: blocked.path(percentEncoded: false), contents: Data())
        let log = FileLog(directory: blocked)
        await log.write(LogEntry(time: Date(), kind: "lost"))
        #expect(await log.droppedEntries == 1)
    }

    @Test func fileNamesReadBackAsTheirStartTime() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(FileLog.startTime(of: FileLog.fileName(date, suffix: 0)) == date)
        #expect(FileLog.startTime(of: FileLog.fileName(date, suffix: 3)) == date)
        #expect(FileLog.startTime(of: "log-garbage.jsonl") == nil)
        #expect(FileLog.startTime(of: "notes.txt") == nil)
    }

    @Test func theStandardFolderIsUnderLibraryLogs() async {
        let home = URL(filePath: "/Users/someone", directoryHint: .isDirectory)
        #expect(
            FileLog.standard(home: home).directory.path(percentEncoded: false)
                == "/Users/someone/Library/Logs/\(Brand.dataDirectoryName)/")
    }
}

@Suite struct DevTraceTests {
    @Test func tracingIsOffUnlessAskedFor() throws {
        let tmp = TempFolder()
        defer { tmp.cleanUp() }
        #expect(DevTrace.start(environment: [:], defaultDirectory: tmp.url) == nil)
        #expect(DevTrace.start(environment: ["ZY_TRACE": "0"], defaultDirectory: tmp.url) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: tmp.url.path(percentEncoded: false)).isEmpty)
    }

    @Test func aDebugBuildTracesToTheChosenFolder() async throws {
        #expect(DevTrace.isCompiledIn, "tests run as a debug build")
        let tmp = TempFolder()
        defer { tmp.cleanUp() }
        let chosen = tmp.sub("trace-here")
        let trace = try #require(
            DevTrace.start(
                environment: ["ZY_TRACE": "1", "ZY_TRACE_DIR": chosen.path(percentEncoded: false)],
                defaultDirectory: tmp.sub("default")))
        await trace.write("round 1 request sent")
        #expect(trace.file.deletingLastPathComponent().standardizedFileURL == chosen.standardizedFileURL)
        #expect(mode(chosen) == 0o700)
        #expect(mode(trace.file) == 0o600)
        let text = try String(contentsOf: trace.file, encoding: .utf8)
        #expect(text == "round 1 request sent\n")
        #expect(!FileManager.default.fileExists(atPath: tmp.sub("default").path(percentEncoded: false)))
    }
}
