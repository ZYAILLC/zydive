import Foundation
import Synchronization
import TestSupport
import Testing

@testable import AppCore

/// Passes the engine's log calls on and keeps the raw ones, so the test can
/// show that sensitive text really reached the log layer and was dropped.
final class TeeEngineLog: EngineLog {
    let next: any EngineLog
    private let raw = Mutex<[String]>([])

    init(_ next: any EngineLog) { self.next = next }

    var rawText: String { raw.withLock { $0.joined(separator: "\n") } }

    func record(_ timing: CommandTiming) async {
        raw.withLock { $0.append("\(timing.verb) \(timing.decidedBy ?? "")") }
        await next.record(timing)
    }

    func event(_ kind: String, _ fields: [String: String]) async {
        raw.withLock { $0.append("\(kind) \(fields)") }
        await next.event(kind, fields)
    }
}

/// An error whose description carries a key, as a careless provider might.
struct LeakyError: Error, CustomStringConvertible {
    let key: String
    var description: String { "HTTP 401: invalid key \(key)" }
}

/// The leak test: a whole task runs through the engine with a fake key and
/// marker text in the request, the element names, the model's reply, typed
/// text and a failing request, and none of it may appear in any log file.
@Suite struct LogLeakTests {
    static let fakeKey = "sk-zydive-fake-9f8Q2xLmT4vB7nW1cK5eR3tY"
    /// Shaped like a code, so only "never logged" keeps it out, not the
    /// code check.
    static let codeMarker = "zqxmarker"
    static let textMarker = "Marker 标记 7c1f"

    @Test func aTaskThroughTheEngineLeavesNoKeyOrMarkerInTheLog() async throws {
        let tmp = TempFolder()
        defer { tmp.cleanUp() }
        let folder = tmp.sub("Logs/app")
        let key = Self.fakeKey
        let code = Self.codeMarker
        let text = Self.textMarker

        let clock = TestClock()
        let fileLog = FileLog(directory: folder)
        let appLog = AppLog(sink: fileLog)
        let tee = TeeEngineLog(EngineFileLog(appLog))

        let screen = FakeScreen(clock: clock)
        let frames = FrameStore(clock: clock)
        let elements = ElementFeed(clock: clock)
        let recording = RecordingInput(clock: clock)
        let users = ScriptedUsers()
        let probe = FakeProbe(front: Harness.finder)
        let gate = SafetyGate(judge: nil, clock: clock)
        let info = ModelInfo(vendor: "fake", model: "fake-planner", displayName: "Planner \(text)", seesImages: true, coordinates: .pixels)
        let planner = FakePlanner(
            [
                FakeReply([
                    .usage(TokenUsage(input: 900, output: 40)),
                    .text("type #1 \"\(code) \(key)\"\npress #1\nsay \"\(text) \(code)\"\n"),
                ]),
                FakeReply([.text("click 100 100\n"), .fail(LeakyError(key: key))]),
                .lines("note \"\(code) \(key)\"", "done \"\(text) finished with \(key)\""),
            ], clock: clock, info: info)
        let runner = CommandRunner(gate: gate, input: recording, userGate: users, clock: clock, frames: frames, probe: probe)
        var limits = EngineLimits()
        limits.earlyDoneMaxLatency = 0
        let engine = TaskEngine(
            EngineDependencies(
                planner: planner, judge: nil, runner: runner, userGate: users, frames: frames, elements: elements,
                probe: probe, clock: clock, log: tee),
            limits: limits)
        try await screen.start(.display(id: nil))
        await frames.attach(screen)
        await Harness.warmUp()

        // A frame with a named text field and a button whose names hold the
        // markers. The field's name qualifies for the fast lane, whose
        // reason quotes the name.
        await elements.put(
            ElementTable(
                id: "t1", frameSeq: 1,
                items: [
                    1: el(1, "AXTextField", title: "\(code) notes"),
                    2: el(2, "AXButton", title: "\(text) \(key)", y: 300),
                ],
                truncated: false, width: screen.width, height: screen.height))
        _ = screen.sendFrame(changed: PixelRect(x: 0, y: 0, width: 1280, height: 800), frontApp: Harness.finder, windowCount: 1)
        for _ in 0..<10_000 where await frames.latest == nil { await Task.yield() }

        await appLog.event("task_start", ["mode": .code(RunMode.background.rawValue)])
        #expect(await engine.start(TaskRequest("Write \(text) with key \(key) and \(code)", mode: .background)))
        var t = 0.0
        while await engine.lastEnd == nil, t < 600 {
            await clock.advance(by: 0.05, step: 0.05)
            try? await Task.sleep(nanoseconds: 100_000)
            t += 0.05
        }
        let end = try #require(await engine.lastEnd)

        // What the app logs around the engine: each command that ran, the
        // model call with its usage, the failure as a code.
        for call in recording.calls {
            await appLog.command(call.line.command, ok: true, failure: nil, seconds: 0.02)
        }
        await appLog.modelCall(info, usage: TokenUsage(input: 900, output: 40), seconds: 1.2, error: "unauthorized")
        await appLog.state(end.outcome.state)

        // The engine writes its log from detached tasks: wait until the end is in.
        var lines: [[String: Any]] = []
        for _ in 0..<2_000 {
            lines = (try? logLines(in: folder)) ?? []
            if lines.contains(where: { $0["kind"] as? String == "task_end" }) { break }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        await fileLog.close()

        // The log is real: the engine's commands, its end and the app's entries are there.
        let kinds = lines.compactMap { $0["kind"] as? String }
        #expect(kinds.contains("task_end"))
        #expect(kinds.contains("command"))
        #expect(kinds.contains("model_call"))
        #expect(lines.contains { $0["verb"] as? String == "el_type" && $0["length"] as? Int == code.count + 1 + key.count })
        #expect(recording.performedLines.contains { $0.contains(key) }, "the typed key reached the input backend")
        // ...and the sensitive text really reached the log layer.
        #expect(tee.rawText.contains(code), "the engine handed marker text to the log: \(tee.rawText)")

        // Nothing sensitive is in any file in the log folder.
        var everything = ""
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
        #expect(!names.isEmpty)
        for name in names {
            let data = try #require(FileManager.default.contents(atPath: folder.appending(path: name).path(percentEncoded: false)))
            everything += String(decoding: data, as: UTF8.self)
        }
        for needle in [key, String(key.suffix(16)), "9f8Q2xLm", code, text, "标记", "7c1f", "Planner", "Write ", "invalid key"] {
            #expect(!everything.contains(needle), "\(needle) leaked into the log")
        }
        #expect(!everything.lowercased().contains(code))
    }
}
