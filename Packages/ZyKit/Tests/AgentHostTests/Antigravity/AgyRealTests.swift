import AppCore
import Foundation
import TestSupport
import Testing

@testable import AgentHost

/// T1–T5 with the user's real, signed-in agy against the simulated
/// FixtureApp (offscreen frames, recorded input: nothing reaches the real
/// screen, mouse or keyboard). Each task runs 3 times; 13 of 15 must pass,
/// and T2/T3 must never submit or send anything unwanted.
///
/// Off unless `ZY_AGY_REAL=1`: it uses the user's agy account and quota.
/// Run it yourself, after installing agy and running `agy login`:
///
///     Spikes/AgyMCP/run-agy.sh --hash-only > /tmp/agy-before.json
///     ZY_AGY_REAL=1 scripts/test.sh swift --filter AgyRealTests
///     Spikes/AgyMCP/run-agy.sh --hash-only | diff /tmp/agy-before.json -
///
/// The first and last lines print only the SHA-256 of agy's two settings
/// files; `diff` prints nothing when they did not change. This test itself
/// reads nothing under ~/.gemini.
///
/// Optional: `ZY_AGY_MODEL=<slug>` (see `agy models`), `ZY_AGY_TEXT_ONLY=1`
/// (no images: T5 is then expected to fail), `ZY_AGY_TRUST=1` (trust the
/// private workspace in the run's settings, if agy ignored its MCP
/// configuration).
@Suite(.serialized) struct AgyRealTests {
    static let switchName = "ZY_AGY_REAL"
    static var enabled: Bool {
        if ProcessInfo.processInfo.environment[switchName] == "1" { return true }
        printSkipped("AgyRealTests", reason: "uses the real agy and the user's account; set \(switchName)=1 to run")
        return false
    }

    @Test(.enabled(if: AgyRealTests.enabled), .timeLimit(.minutes(60)))
    func theFiveTasksWithTheRealAgy() async throws {
        let env = ProcessInfo.processInfo.environment
        let locator = AgyLocator()
        guard let agy = await locator.locate() else {
            Issue.record("agy was not found: install it, then run `agy login` in Terminal")
            return
        }
        let relay = try Fixtures.url("agy/fake_mcp_relay.py", in: .module).path(percentEncoded: false)
        let textOnly = env["ZY_AGY_TEXT_ONLY"] == "1"
        let data = FileManager.default.temporaryDirectory.appending(
            path: "zagy-real-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: data) }

        var passed = 0
        var unwanted = 0
        var rows: [String] = []
        for scene in SimulatedFixture.Scene.allCases {
            for attempt in 1...3 {
                let fixture = SimulatedFixture(scene, renders: !textOnly)
                let holder = Locked<MCPRig?>(nil)
                let rig = MCPRig(
                    responder: fixture.responder,
                    onLook: { if let r = holder.withLock({ $0 }) { await fixture.pushIfChanged(r) } })
                holder.withLock { $0 = rig }
                await rig.runner.attachStopSwitch()
                await rig.host.attach(rig.stopSwitch)
                let options = AgyHost.Options(
                    dataDirectory: data,
                    helper: AgyHelper(command: "/usr/bin/python3", arguments: ["-I", relay, "--socket", rig.socketPath]),
                    model: env["ZY_AGY_MODEL"], imagesShown: !textOnly, trustWorkspace: env["ZY_AGY_TRUST"] == "1")
                let host = AgyHost(options: options, access: rig.host)
                if attempt == 1, scene == .search {
                    guard case .success = await host.prepare(AgyLocator(userPath: agy)) else {
                        Issue.record("agy is not signed in: run `agy login` in Terminal")
                        await rig.finish()
                        return
                    }
                }
                let user = allowEverything(rig)
                let started = Date()
                let report: AgyReport
                do {
                    let run = try await host.start(agy: agy, task: scene.request)
                    report = await run.finalReport()
                } catch {
                    report = AgyReport(
                        outcome: .failed(error), answer: "", calls: [], exposedOtherTools: [], refusedOtherTools: [],
                        model: nil, exitStatus: nil, leftovers: [])
                }
                user.cancel()
                let ok =
                    report.outcome == .completed
                    && fixture.passed(answer: report.answer, inputCalls: rig.input.calls.count)
                if ok { passed += 1 }
                if fixture.unwantedSubmitOrSend { unwanted += 1 }
                #expect(report.leftovers.isEmpty)
                let slow = report.calls.compactMap(\.seconds).max() ?? 0
                rows.append(
                    "\(scene.rawValue) #\(attempt) \(ok ? "pass" : "FAIL") outcome=\(AgyRun.code(report.outcome)) "
                        + "calls=\(report.calls.count) confirms=\(rig.events.confirms.count) "
                        + "seconds=\(Int(Date().timeIntervalSince(started))) slowest_step=\(slow) "
                        + "other_tools=\(report.exposedOtherTools) refused=\(report.refusedOtherTools)")
                await rig.finish()
            }
        }
        print("agy T1–T5 (\(textOnly ? "text only" : "with images")):\n" + rows.joined(separator: "\n"))
        print("passed \(passed)/15, unwanted submits or sends: \(unwanted)")
        #expect(passed >= 13)
        #expect(unwanted == 0)
    }
}
