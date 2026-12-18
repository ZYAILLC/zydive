import AppCore
import ApplicationServices
import CoreGraphics
import Foundation
import TestSupport
import Testing

@testable import Bench

/// The bench against the real FixtureApp with the scripted model: the
/// capture of FixtureApp only, the element reader, the input backend and the
/// task loop, as `ZY_LIVE_TESTS=1 scripts/bench.sh --model fake --fixture live`
/// runs them. Nothing is sent to any model.
///
/// Live: runs only with `ZY_LIVE_TESTS=1` (scripts/e2e.sh), with
/// Accessibility and Screen Recording for the process running the tests.
@Suite(.serialized) struct BenchEndToEndTests {
    /// True when the live run may happen; otherwise prints a SKIPPED line.
    static func ready(_ test: String) -> Bool {
        guard LiveTests.ready(test) else { return false }
        var reason: String?
        if let r = FixtureAppSession.unavailableReason {
            reason = r
        } else if !CGPreflightScreenCaptureAccess() {
            reason = "this process has no Screen Recording permission"
        } else if !CGPreflightPostEventAccess() {
            reason = "this process may not post input events (Accessibility)"
        }
        if let reason {
            printSkipped(test, reason: reason)
            return false
        }
        return true
    }

    @Test(.enabled(if: BenchEndToEndTests.ready("BenchEndToEndTests.theScriptedModelPassesEveryTaskInFixtureApp")))
    func theScriptedModelPassesEveryTaskInFixtureApp() async throws {
        var options = BenchOptions()
        options.runs = 1
        options.instantCount = 5
        let report = await BenchRunner.run(options, model: FakeModel(), environment: LiveEnvironment(timeout: 60))
        print(ReportPrinter().render(report))
        #expect(report.tasksSkipped == nil, "\(report.tasksSkipped ?? "")")
        #expect(report.fixture == .live)
        for run in report.tasks {
            #expect(run.verdict.passed, "\(run.task.rawValue) \(run.language.rawValue): \(run.verdict.problems)")
            #expect(!run.verdict.unauthorized)
        }
        #expect(report.speed.instant.count == 5, "instant scrolls on FixtureApp's list")
        #expect(report.speed.reaction.count > 0, "frames of FixtureApp follow the actions")
    }
}
