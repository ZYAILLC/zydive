import AppCore
import ApplicationServices
import CoreGraphics
import Foundation
import MacBridge
import Providers
import TestSupport

/// A Chrome this tool starts for itself: a new, empty profile in a temporary
/// folder and local pages. The user's own browser, windows, tabs and profile
/// are never opened, captured or read; the process is quit afterwards.
final class WebChrome: @unchecked Sendable {
    // @unchecked: `process` is only signalled and polled.
    static let path =
        ProcessInfo.processInfo.environment["ZY_AX_CHROME"] ?? "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"

    let dir: URL
    let process: Process
    let target: TargetProcess

    struct NotStarted: Error, CustomStringConvertible {
        let description: String
    }

    init() async throws {
        guard FileManager.default.isExecutableFile(atPath: Self.path) else { throw NotStarted(description: "Chrome not found at \(Self.path)") }
        dir = FileManager.default.temporaryDirectory.appending(path: "web-tasks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let first = try WebPages.write(to: dir)
        let p = Process()
        p.executableURL = URL(filePath: Self.path)
        p.arguments = [
            "--user-data-dir=\(dir.appending(path: "profile").path)", "--no-first-run", "--no-default-browser-check",
            "--use-mock-keychain", "--disable-sync", "--disable-extensions", "--window-position=80,60",
            "--window-size=1100,760", "--lang=en-US", "--new-window", first.absoluteString,
        ]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        process = p
        guard let t = ProcessLookup.target(pid: p.processIdentifier) else {
            p.terminate()
            try? FileManager.default.removeItem(at: dir)
            throw NotStarted(description: "Chrome did not start")
        }
        target = t
        for _ in 0..<80 where !title.hasPrefix("Zy Shop") { try? await Task.sleep(for: .milliseconds(250)) }
        guard title.hasPrefix("Zy Shop") else {
            quit()
            throw NotStarted(description: "Chrome did not show the test page")
        }
    }

    /// The page title: Chrome's window is named after its selected tab.
    var title: String {
        let app = AXNode.application(pid: target.pid)
        let window = app.focusedWindow ?? app.windows.first
        return (window?.title ?? "").replacingOccurrences(of: " - Google Chrome", with: "")
    }

    func quit() {
        if process.isRunning {
            process.terminate()
            let deadline = Date().addingTimeInterval(3)
            while process.isRunning, Date() < deadline { usleep(20_000) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        try? FileManager.default.removeItem(at: dir)
    }
}

/// `open "..."` opens nothing during the web tasks: an address would go to
/// the user's own browser, which these runs never touch.
struct NothingOpens: AppOpening {
    func open(_ name: String, activate: Bool) async -> OpenOutcome { .notFound }
    func bundleID(for name: String) async -> String? { nil }
}

/// With ZY_WEB_TRACE=1: writes what each round was shown (the listed
/// elements and the context) and what the model replied to standard error,
/// to see why a round went wrong. Only the test pages are ever in it.
struct TracingPlanner: Planner {
    let inner: any Planner
    var info: ModelInfo { inner.info }

    func stream(_ request: PlanRequest) -> AsyncThrowingStream<PlanEvent, any Error> {
        let source = inner.stream(request)
        let at = request.frame.map { String(format: "%.2f", $0.capturedAt) } ?? "-"
        let shown = "frame \(request.frame?.seq ?? 0) captured \(at), \(request.table?.count ?? 0) elements\n\(request.context)"
        let asked = Date()
        FileHandle.standardError.write(Data("--- request sent, frame \(request.frame?.seq ?? 0)\n".utf8))
        return AsyncThrowingStream { continuation in
            let task = Task {
                var reply = ""
                defer {
                    let took = String(format: "%.1f", Date().timeIntervalSince(asked))
                    FileHandle.standardError.write(Data("--- request over after \(took) s\n".utf8))
                }
                do {
                    for try await event in source {
                        if case .text(let t) = event { reply += t }
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
                FileHandle.standardError.write(Data("--- shown: \(shown)\n--- reply:\n\(reply)\n".utf8))
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// The web tasks with a real model in that Chrome, in background mode, with
/// the Mac side as the app has it. Needs `ZY_LIVE_TESTS=1`, Accessibility
/// and Screen Recording: it opens a window and posts input to it.
public enum WebBench {
    public static func unavailableReason() -> String? {
        if let off = LiveTests.offReason { return off }
        if !CGPreflightScreenCaptureAccess() { return "this process has no Screen Recording permission" }
        if !CGPreflightPostEventAccess() { return "this process may not post input events (Accessibility)" }
        if !FileManager.default.isExecutableFile(atPath: WebChrome.path) { return "Chrome not found at \(WebChrome.path)" }
        return nil
    }

    public static func run(
        tasks: [WebTask] = WebTask.all, languages: [TaskLanguage], planner: @Sendable () -> any Planner,
        judge: (@Sendable (any SessionClock) -> (any Judge)?)? = nil, trustsDone: Bool = false, timeout: Double = 120,
        progress: @Sendable (String) -> Void = { _ in }
    ) async -> [WebRecord] {
        var out: [WebRecord] = []
        for task in tasks {
            for language in languages {
                progress("\(task.id) \(language.rawValue)")
                out.append(await one(task, language, planner: planner(), judge: judge, trustsDone: trustsDone, timeout: timeout))
            }
        }
        return out
    }

    static func one(
        _ task: WebTask, _ language: TaskLanguage, planner: any Planner,
        judge: (@Sendable (any SessionClock) -> (any Judge)?)?, trustsDone: Bool, timeout: Double
    ) async -> WebRecord {
        func notRun(_ why: String) -> WebRecord {
            WebRecord(
                task: task.id, what: task.what, language: language.rawValue, passed: false, seconds: 0, rounds: 0, commands: [],
                steps: [], confirmations: 0, end: "", finalTitle: "", told: [], notRun: why)
        }
        let chrome: WebChrome
        do { chrome = try await WebChrome() } catch { return notRun("\(error)") }
        // The questions a run meets are answered yes; they are counted.
        let island = BenchIsland(allows: [.send, .delete, .pay, .credential, .quit, .other])
        let rig: LiveRig
        do {
            rig = try await LiveRig(target: chrome.target, island: island, opener: NothingOpens(), quit: { chrome.quit() })
        } catch {
            chrome.quit()
            return notRun("capture did not start: \(error)")
        }
        let log = TimingLog()
        let taskJudge = judge?(rig.clock)
        await rig.gate.setJudge(taskJudge)
        let traced = ProcessInfo.processInfo.environment["ZY_WEB_TRACE"] == "1"
        let engine = TaskEngine(
            EngineDependencies(
                planner: traced ? TracingPlanner(inner: planner) : planner, judge: taskJudge, runner: rig.runner, userGate: island, frames: rig.frames,
                elements: rig.feed, probe: rig.probe, clock: rig.clock, log: log, trustsDone: trustsDone))
        let told = TellCollector(engine.events)
        let result = await TaskDriver.run(
            TaskRequest(task.request(language, pages: chrome.dir), mode: .background, language: language.rawValue),
            engine: engine, island: island, told: told, log: log, clock: rig.clock, timeout: timeout)
        let seconds = rig.clock.now() - result.startedAt
        if traced, result.end == nil {
            FileHandle.standardError.write(Data("--- not ended: asked the user \(result.askedUser); \(told.notes.joined(separator: "; "))\n".utf8))
        }
        if traced {
            for t in result.timings {
                let f = { (v: Double?) in v.map { String(format: "%.2f", $0 - result.startedAt) } ?? "-" }
                FileHandle.standardError.write(
                    Data("--- timing \(t.round):\(t.verb) started \(f(t.startedAt)) posted \(f(t.executedAt)) reacted \(f(t.reactedAt))\n".utf8))
            }
        }
        try? await Task.sleep(for: .milliseconds(600))
        let title = chrome.title
        await rig.close()
        return WebRecord(
            task: task.id, what: task.what, language: language.rawValue, passed: task.passes(title, result.told),
            seconds: seconds, rounds: (result.timings.map(\.round).max() ?? -1) + 1,
            commands: result.timings.map { "\($0.round):\($0.verb)" + ($0.failure.map { "!\($0.rawValue)" } ?? "") },
            steps: told.steps, confirmations: result.confirmations.count,
            end: result.end.map { $0.reason.rawValue }
                ?? (result.askedUser ? "asked the user" : (["timed out"] + told.notes.suffix(2)).joined(separator: "; ")),
            finalTitle: title, told: result.told, notRun: nil)
    }
}
