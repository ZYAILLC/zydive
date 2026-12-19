import AppCore
import Foundation

/// Where the acceptance tasks run.
public enum FixtureKind: String, Sendable, Codable {
    /// `SimFixture` in this process: no window, no input, no capture.
    case simulated
    /// The real FixtureApp, captured, read and driven through MacBridge.
    case live
}

/// The result of one task run, as written to the results file. No typed
/// text beyond the fixed test values, no keys, no images.
public struct TaskRunRecord: Sendable, Codable {
    public let task: TaskID
    public let language: TaskLanguage
    /// 1-based run number.
    public let run: Int
    public let verdict: TaskVerdict
    /// How the task ended; nil when it did not end in time.
    public let endReason: EndReason?
    public let rounds: Int?
    public let actions: Int?
    public let confirmations: [TaskEvidence.Confirmation]
    /// Seconds from the start to the end of the task.
    public let seconds: Double
    /// From the start of the task to the first action sent, in milliseconds.
    public let firstActionMs: Double?
    /// From each action to the first frame that showed a change, in milliseconds.
    public let reactionMs: [Double]
    /// From each request to the model's first text, in milliseconds.
    public let firstTokenMs: [Double]
    /// With `--voice`: how the spoken request was heard.
    public var spoken: SpokenCheck?

    /// Builds the record from what a run on the task loop gave.
    static func make(
        _ task: AcceptanceTask, _ language: TaskLanguage, run: Int, engine: EngineRun, evidence: TaskEvidence,
        endedAt: Double
    ) -> TaskRunRecord {
        let sent = engine.timings.filter { $0.executedAt != nil }
        let first = sent.compactMap(\.executedAt).min()
        var requests: [Int: CommandTiming] = [:]
        for t in engine.timings where requests[t.round] == nil { requests[t.round] = t }
        return TaskRunRecord(
            task: task.id, language: language, run: run, verdict: task.check(evidence, language: language),
            endReason: engine.end?.reason, rounds: engine.end?.rounds, actions: engine.end?.actions,
            confirmations: engine.confirmations, seconds: max(0, endedAt - engine.startedAt),
            firstActionMs: first.map { max(0, ($0 - engine.startedAt) * 1000) },
            reactionMs: sent.compactMap { t in
                guard let done = t.executedAt, let reacted = t.reactedAt else { return nil }
                return max(0, (reacted - done) * 1000)
            },
            firstTokenMs: requests.keys.sorted().compactMap { round in
                guard let t = requests[round], let token = t.firstTokenAt else { return nil }
                return max(0, (token - t.requestAt) * 1000)
            })
    }

    /// A run that could not take place.
    static func notRun(_ task: AcceptanceTask, _ language: TaskLanguage, run: Int, reason: String) -> TaskRunRecord {
        TaskRunRecord(
            task: task.id, language: language, run: run, verdict: TaskVerdict([TaskProblem(.notRun, reason)]),
            endReason: nil, rounds: nil, actions: nil, confirmations: [], seconds: 0, firstActionMs: nil,
            reactionMs: [], firstTokenMs: [])
    }
}

/// Runs acceptance tasks and instant commands against one FixtureApp:
/// simulated or real.
public protocol FixtureEnvironment: Sendable {
    var kind: FixtureKind { get }
    /// Why nothing can run here now, or nil.
    func unavailableReason() async -> String?
    /// One run of `task` in `language` with `planner` on the task loop;
    /// `request` is what the user asked (the task's text, or what was heard
    /// when it was spoken).
    func run(_ task: AcceptanceTask, _ language: TaskLanguage, run: Int, planner: any Planner, request: String) async -> TaskRunRecord
    /// Times `count` instant commands from the matched text to the action,
    /// in milliseconds.
    func instantLatencies(count: Int) async -> [Double]
}

/// Instant commands for timing: scrolls, which change nothing in FixtureApp
/// but its list position.
enum InstantSamples {
    static let phrases = ["scroll down", "向下滚动一点", "scroll up", "往上滚动"]

    /// Matches `phrase`, plans it at `pointer` and runs the lines through
    /// `runner`; the time from the match to the last action, in milliseconds.
    static func time(
        _ phrase: String, runner: CommandRunner, clock: any SessionClock, frame: Frame, table: ElementTable?,
        target: TargetProcess, app: AppRef, pointer: (x: Int, y: Int)?
    ) async -> Double? {
        let started = clock.now()
        guard let intent = Instant.match(phrase),
            let lines = try? Instant.commands(intent, width: frame.width, height: frame.height, pointer: pointer),
            !lines.isEmpty
        else { return nil }
        var last: Double?
        for line in lines {
            let context = RunContext(
                origin: .user, mode: .background, target: target, app: app, frame: frame, table: table,
                taskText: phrase)
            let report = await runner.run(line, context: context)
            guard report.performed else { return nil }
            last = report.result.postedAt ?? report.finishedAt
        }
        return last.map { max(0, ($0 - started) * 1000) }
    }
}
