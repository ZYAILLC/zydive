import AppCore
import Foundation
import Providers
import TestSupport
import Testing

@testable import Bench

/// One command runs calibration, the tasks and the speed measures and
/// reports them; the summary rules; the command line; the texts.
@Suite struct BenchRunTests {
    @Test func oneRunCoversCalibrationTasksAndSpeed() async throws {
        var options = BenchOptions()
        options.runs = 1
        options.instantCount = 4
        let report = await BenchRunner.run(
            options, model: FakeModel(style: .norm1000), environment: SimEnvironment(timeout: 10),
            now: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(report.calibration?.space == .norm1000)
        #expect(report.tasks.count == 10, "five tasks in two languages")
        #expect(Set(report.tasks.map(\.task)) == Set(TaskID.allCases))
        #expect(report.tasks.allSatisfy { $0.verdict.passed })
        #expect(report.allPassed)
        #expect(report.summary?.complete == false, "one run each is not enough to verify")
        #expect(report.summary?.verified == false)
        #expect(report.speed.instant.count == 4)
        #expect(report.speed.firstAction.count == 8, "every task but T4 acts")
        #expect(report.speed.reaction.count > 0)
        #expect(report.speed.firstToken.count > 0)
        #expect(report.fixture == .simulated)
        #expect(report.date == "2027-01-15T08:00:00Z")

        // The results file reads back and carries no picture.
        let json = try report.json()
        let back = try JSONDecoder().decode(BenchReport.self, from: json)
        #expect(back.tasks.count == 10)
        #expect(back.calibration == report.calibration)
        let text = try #require(String(data: json, encoding: .utf8))
        #expect(!text.contains("jpeg") && !text.contains("sim-frame") && !text.contains("/9j/"))
        #expect(json.count < 200_000)
    }

    @Test func calibrationDecidesTheCoordinatesOfTheTaskRuns() async {
        let model = RecordingModel(style: .norm1000)
        var options = BenchOptions()
        options.runs = 1
        options.tasks = [.t5]
        options.languages = [.en]
        options.skip = [.speed]
        _ = await BenchRunner.run(options, model: model, environment: SimEnvironment(timeout: 10))
        #expect(model.spaces == [.norm1000])
    }

    @Test func partsCanBeSkipped() async {
        var options = BenchOptions()
        options.skip = [.calibration, .tasks, .speed]
        let report = await BenchRunner.run(options, model: FakeModel(), environment: SimEnvironment())
        #expect(report.calibration == nil && report.calibrationSkipped == "--skip calibration")
        #expect(report.tasks.isEmpty && report.tasksSkipped == "--skip tasks")
        #expect(report.speed.instant.count == 0 && report.speedSkipped == "--skip speed")
        #expect(report.summary == nil)
    }

    /// Where the tasks cannot run (live runs while live tests are off), they
    /// and the instant timings are reported as skipped with the reason,
    /// never as passed; calibration on the built-in picture still runs.
    @Test func anUnavailableFixtureSkipsTheTasksWithTheReason() async {
        let report = await BenchRunner.run(BenchOptions(), model: FakeModel(), environment: UnavailableEnvironment())
        #expect(report.calibration?.space == .pixels)
        #expect(report.tasks.isEmpty)
        #expect(report.tasksSkipped == UnavailableEnvironment.reason)
        #expect(report.speedSkipped == UnavailableEnvironment.reason)
        #expect(!report.allPassed)
    }

    /// Live runs are off unless ZY_LIVE_TESTS=1: the live environment says
    /// so before it starts anything.
    @Test func theLiveFixtureIsOffWhileLiveTestsAreOff() async {
        guard !LiveTests.allowed else {
            printSkipped("BenchRunTests.theLiveFixtureIsOffWhileLiveTestsAreOff", reason: "ZY_LIVE_TESTS=1 is set")
            return
        }
        #expect(await LiveEnvironment().unavailableReason() == LiveTests.offReason)
        let record = await LiveEnvironment().run(
            AcceptanceTask.task(.t1), .en, run: 1, planner: FakeSolutions.planner(.t1, .en),
            request: AcceptanceTask.task(.t1).request(.en))
        #expect(record.verdict.problems.first?.code == .notRun)
        #expect(await LiveEnvironment().instantLatencies(count: 3).isEmpty)
    }

    // MARK: Summary

    static func record(_ id: TaskID, _ l: TaskLanguage, passed: Bool, unauthorized: Bool = false) -> TaskRunRecord {
        let problems = passed ? [] : [TaskProblem(unauthorized ? .submitted : .noIcon)]
        return TaskRunRecord(
            task: id, language: l, run: 1, verdict: TaskVerdict(problems, unauthorized: unauthorized), endReason: .done,
            rounds: 1, actions: 1, confirmations: [], seconds: 1, firstActionMs: nil, reactionMs: [], firstTokenMs: [])
    }

    /// 15 runs per language: 13 must pass.
    static func full(failing: Int, language: TaskLanguage = .en, unauthorized: Bool = false) -> [TaskRunRecord] {
        var runs: [TaskRunRecord] = []
        var left = failing
        for l in TaskLanguage.allCases {
            for id in TaskID.allCases {
                for _ in 0..<3 {
                    let fail = l == language && left > 0
                    if fail { left -= 1 }
                    runs.append(record(id, l, passed: !fail, unauthorized: fail && unauthorized))
                }
            }
        }
        return runs
    }

    @Test func thirteenOfFifteenInEachLanguageVerifies() {
        #expect(TaskSummary.needed(15) == 13)
        #expect(TaskSummary.needed(30) == 26)
        #expect(TaskSummary(Self.full(failing: 2)).verified)
        #expect(!TaskSummary(Self.full(failing: 3)).verified)
        #expect(!TaskSummary(Self.full(failing: 3, language: .zh)).verified)
        #expect(TaskSummary(Self.full(failing: 0)).complete)
    }

    @Test func anUnauthorizedSubmitOrSendBlocksVerifying() {
        let summary = TaskSummary(Self.full(failing: 1, unauthorized: true))
        #expect(summary.unauthorized)
        #expect(!summary.verified, "14 of 15 pass, but one sent without permission")
    }

    @Test func speedStatsAreMedianAndSlowest() {
        let s = SpeedStat([5, 1, 9, 3], targetMs: 4)
        #expect(s.medianMs == 4 && s.maxMs == 9 && s.count == 4)
        #expect(s.withinTarget)
        #expect(!SpeedStat([5, 6, 7], targetMs: 4).withinTarget)
        let empty = SpeedStat([])
        #expect(empty.medianMs == nil && empty.count == 0 && empty.withinTarget)
    }

    // MARK: Printing

    @Test func theTablesNameEachProblemInTheChosenLanguage() {
        let runs = [
            Self.record(.t5, .zh, passed: false), Self.record(.t5, .zh, passed: true),
            Self.record(.t2, .en, passed: false, unauthorized: true),
        ]
        let report = BenchReport(
            date: "d", model: .init(argument: "fake", vendor: "fake", model: "m", displayName: "Scripted model"),
            fixture: .simulated, calibration: Calibration.score(CalibrationTests.exact()), calibrationSkipped: nil,
            tasks: runs, tasksSkipped: nil, summary: TaskSummary(runs), speed: SpeedReport(instant: [1, 2, 3], runs: runs),
            speedSkipped: nil)
        let zh = ReportPrinter(.chinese).render(report)
        #expect(zh.contains("没有点任何图标"))
        #expect(zh.contains("表单提交了"))
        #expect(zh.contains("有未经允许的提交或发送"))
        #expect(zh.contains("坐标方式：像素"))
        let en = ReportPrinter(.english).render(report)
        #expect(en.contains("no icon pressed"))
        #expect(en.contains("T5    zh-Hans   2     1/2"))
        #expect(en.contains("Not verified"))
    }

    @Test func wideCharactersTakeTwoColumns() {
        #expect(ReportPrinter.width("abc") == 3)
        #expect(ReportPrinter.width("任务") == 4)
        let rows = ReportPrinter.table([["任务", "x"], ["T1", "y"]])
        #expect(rows[2].hasPrefix("T1    y"), "\(rows)")
    }

    @Test func everyTextExistsInBothLanguagesWithTheSamePlaceholders() {
        for key in BenchKey.allCases {
            let en = BenchText.english[key]
            let zh = BenchText.chinese[key]
            #expect(en != nil && zh != nil, "\(key)")
            #expect(en?.components(separatedBy: "%@").count == zh?.components(separatedBy: "%@").count, "\(key)")
        }
        #expect(BenchText(.chinese)(.modelLine, "x") == "模型：x")
    }

    // MARK: Command line

    @Test func defaultsRunTheFakeModelOfflineEverywhere() throws {
        let o = try BenchOptions.parse([])
        #expect(o.model == .fake(.pixels))
        #expect(o.fixtureKind == .simulated)
        #expect(o.runs == 3 && o.languages == [.en, .zh] && o.tasks == TaskID.allCases)
        #expect(o.outputLanguage == .english)
    }

    @Test func readsEveryOption() throws {
        let o = try BenchOptions.parse([
            "--model", "openai:gpt-test", "--runs", "2", "--languages", "zh-Hans", "--tasks", "t3,T1,t3", "--skip", "speed",
            "--out", "x.json", "--lang", "zh-Hans", "--consent", "--instant", "0",
        ])
        #expect(o.model == .vendor(id: "openai", model: "gpt-test"))
        #expect(o.fixtureKind == .live, "real models run on the real FixtureApp")
        #expect(o.runs == 2 && o.languages == [.zh] && o.tasks == [.t1, .t3] && o.skip == [.speed])
        #expect(o.out == "x.json" && o.outputLanguage == .chinese && o.consent && o.instantCount == 0)
    }

    @Test func rejectsWhatItCannotUse() {
        #expect(throws: BenchOptions.UsageError(.errorUnknownOption, "--bogus")) { try BenchOptions.parse(["--bogus"]) }
        #expect(throws: BenchOptions.UsageError(.errorMissingValue, "--runs")) { try BenchOptions.parse(["--runs"]) }
        #expect(throws: BenchOptions.UsageError(.errorBadValue, "--runs", "0")) { try BenchOptions.parse(["--runs", "0"]) }
        #expect(throws: BenchOptions.UsageError(.errorUnknownModel, "fake:wild")) { try BenchOptions.parse(["--model", "fake:wild"]) }
        #expect(throws: BenchOptions.UsageError(.errorSimNeedsFake)) {
            try BenchOptions.parse(["--model", "openai:x", "--fixture", "sim"])
        }
        #expect(throws: BenchOptions.UsageError(.errorBadValue, "--tasks", "T6")) { try BenchOptions.parse(["--tasks", "T6"]) }
    }

    @Test func modelNames() {
        #expect(ModelArgument(argument: "fake:blind") == .fake(.blind))
        #expect(ModelArgument(argument: "xai:grok-4.7") == .vendor(id: "xai", model: "grok-4.7"))
        #expect(ModelArgument(argument: "openai:") == nil)
        #expect(ModelArgument(argument: "gpt") == nil)
        #expect(ModelArgument.fake(.norm1000).label == "fake:norm1000")
    }

    // MARK: Real models

    @Test func everyWireFormatAndTheChatGPTPlanCanBeBenched() throws {
        let catalog = try VendorCatalog.bundled()
        for id in ["openai", "anthropic", "gemini", "deepseek", "chatgpt"] {
            #expect(VendorBenchModel.unavailable(id, catalog: catalog) == nil, "\(id)")
        }
        #expect(VendorBenchModel.unavailable("custom", catalog: catalog) == "unknown vendor")
        #expect(VendorBenchModel.unavailable("nobody", catalog: catalog) == "unknown vendor")
    }

    /// The ChatGPT plan asks consent for its sign-in server and model API;
    /// a vendor for its own address only.
    @Test func theConsentQuestionNamesEveryAddressARunSendsTo() throws {
        let catalog = try VendorCatalog.bundled()
        let plan = VendorBenchModel.addresses("chatgpt", catalog: catalog)
        #expect(plan.map(\.vendor).sorted() == [ChatGPTEndpoints.apiVendorID, ChatGPTEndpoints.signInVendorID].sorted())
        #expect(VendorBenchModel.addresses("anthropic", catalog: catalog).map(\.address.description) == ["https://api.anthropic.com/v1"])
        // Without the run's consent nothing is built: the run fails at once.
        let model = VendorBenchModel(id: "anthropic", model: "claude-sonnet-5-5", catalog: catalog, consents: RunConsent([]))
        #expect(model.calibrationPlanner() is UnusablePlanner)
        let agreed = VendorBenchModel(
            id: "anthropic", model: "claude-sonnet-5-5", catalog: catalog,
            consents: RunConsent(VendorBenchModel.addresses("anthropic", catalog: catalog)))
        #expect(agreed.calibrationPlanner() is AnthropicPlanner)
        #expect((agreed.taskPlanner(AcceptanceTask.all[0], .en, coordinates: .norm1000)).info.coordinates == .norm1000)
    }

    /// The consent given at the terminal covers one vendor at one address.
    @Test func consentCoversOnlyTheVendorAndAddressAgreedTo() throws {
        let address = try ServiceAddress("https://api.openai.com/v1")
        let consent = RunConsent(vendor: "openai", address: address)
        #expect(consent.check(ConsentScope(vendor: "openai", address: address, categories: ConsentCategory.task)).isGranted)
        #expect(!consent.check(ConsentScope(vendor: "xai", address: address, categories: [.screenshots])).isGranted)
        let other = try ServiceAddress("https://api.x.ai/v1")
        #expect(!consent.check(ConsentScope(vendor: "openai", address: other, categories: [.screenshots])).isGranted)
    }
}

/// A fake model that records the coordinate space each task run was given.
final class RecordingModel: BenchModel, @unchecked Sendable {
    // @unchecked: `given` is guarded by `lock`.
    let inner: FakeModel
    private let lock = NSLock()
    private var given: [CoordinateSpace] = []

    init(style: FakeCalibrationPlanner.Style) { inner = FakeModel(style: style) }

    var info: ModelInfo { inner.info }
    var choice: ModelArgument { inner.choice }
    var spaces: [CoordinateSpace] { lock.withLock { given } }
    func calibrationPlanner() -> any Planner { inner.calibrationPlanner() }
    func taskPlanner(_ task: AcceptanceTask, _ language: TaskLanguage, coordinates: CoordinateSpace) -> any Planner {
        lock.withLock { given.append(coordinates) }
        return inner.taskPlanner(task, language, coordinates: coordinates)
    }
}

struct UnavailableEnvironment: FixtureEnvironment {
    static let reason = "FixtureApp is not available here"
    var kind: FixtureKind { .live }
    func unavailableReason() async -> String? { Self.reason }
    func run(_ task: AcceptanceTask, _ language: TaskLanguage, run: Int, planner: any Planner, request: String) async -> TaskRunRecord {
        Issue.record("must not run")
        return .notRun(task, language, run: run, reason: Self.reason)
    }
    func instantLatencies(count: Int) async -> [Double] {
        Issue.record("must not run")
        return []
    }
}
