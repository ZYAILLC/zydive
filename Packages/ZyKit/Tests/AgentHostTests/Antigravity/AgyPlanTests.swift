import AppCore
import Foundation
import TestSupport
import Testing

@testable import AgentHost

/// Antigravity as the task model: the Models page row (found, signed in,
/// agreed to) and what the island shows of a run.
@MainActor @Suite(.serialized) struct AgyPlanTests {
    final class Probe: Sendable {
        private let value = Locked<AgyAvailability>(.notInstalled)
        func set(_ a: AgyAvailability) { value.withLock { $0 = a } }
        var current: AgyAvailability { value.withLock { $0 } }
    }

    @MainActor struct Page {
        let store = SettingsStore(backend: MemorySettingsBackend())
        let settings: SettingsModel
        let consents: ConsentStore
        let probe = Probe()
        let plan: AgyPlanModel

        init() {
            settings = SettingsModel(store: store, reactor: SettingsReactor(sink: OtherToolsSink()), system: QuietSystem())
            consents = ConsentStore(settings: store)
            let probe = probe
            plan = AgyPlanModel(settings: settings, consents: consents) { probe.current }
        }
    }

    @Test func notInstalledOrSignedOutCannotRunTasks() async {
        let page = Page()
        await page.plan.refresh()
        #expect(page.plan.availability == .notInstalled)
        #expect(page.plan.use() == .notReady)
        page.probe.set(.signedOut("/opt/homebrew/bin/agy"))
        await page.plan.refresh()
        #expect(page.plan.availability.path == "/opt/homebrew/bin/agy")
        #expect(page.plan.use() == .notReady)
        page.plan.agreeAndUse()
        #expect(page.settings.settings.taskModel == nil, "nothing is chosen while agy cannot run")
        #expect(page.consents.records.isEmpty)
    }

    @Test func usingItAsksWhatGetsSentFirstThenRunsTasks() async throws {
        let page = Page()
        page.probe.set(.ready("/opt/homebrew/bin/agy"))
        await page.plan.refresh()
        guard case .needsConsent(let scope) = page.plan.use() else {
            Issue.record("used without the user's agreement")
            return
        }
        #expect(scope.vendor == AgyPlan.vendorID)
        #expect(scope.address.host == AgyPlan.serviceHost)
        #expect(scope.categories == [.requestText, .screenshots, .appText], "custom instructions and memory are not sent")
        #expect(page.settings.settings.taskModel == nil)
        page.plan.agreeAndUse()
        #expect(page.settings.settings.taskModel == AgyPlan.choice)
        #expect(page.plan.inUse)
        #expect(page.consents.check(AgyPlan.consentScope).isGranted)
        // Agreed once: using it again needs no question.
        page.settings.setTaskModel(nil)
        #expect(page.plan.use() == .done)
        #expect(page.plan.inUse)
        // Stop using: the choice and the agreement go.
        page.plan.stopUsing()
        #expect(page.settings.settings.taskModel == nil)
        #expect(!page.consents.check(AgyPlan.consentScope).isGranted)
    }

    @Test func runEventsBecomeIslandEventsAndNotes() {
        #expect(AgyTaskEvents.map(.ready(model: "m", otherTools: [])).events.count == 1)
        #expect(AgyTaskEvents.map(.slow(tool: "zydive_act", seconds: 9.4)).note == .slow(seconds: 9))
        #expect(AgyTaskEvents.map(.quiet(seconds: 60)).note == .quiet(seconds: 60))
        #expect(AgyTaskEvents.map(.refusedOtherTool("shell")).note == .refusedTool("shell"))
        #expect(AgyTaskEvents.map(.text("partial")).events.isEmpty, "agy's words show only at the end")
    }

    static func report(_ outcome: AgyOutcome, answer: String = "", calls: [AgyToolCall] = []) -> AgyReport {
        AgyReport(
            outcome: outcome, answer: answer, calls: calls, exposedOtherTools: [], refusedOtherTools: [], model: nil,
            exitStatus: 0, leftovers: [])
    }

    @Test func onlyACompletedRunIsDone() {
        let act = AgyToolCall(tool: MCPTools.act, state: "DONE", failed: false, seconds: 1)
        let failedAct = AgyToolCall(tool: MCPTools.act, state: "DONE", failed: true, seconds: 1)
        let look = AgyToolCall(tool: MCPTools.look, state: "DONE", failed: false, seconds: 1)
        let done = AgyTaskEvents.outcome(Self.report(.completed, answer: " Sent. ", calls: [look, act, failedAct, act]))
        #expect(done.state == .done)
        #expect(done.summary == "Sent.")
        #expect(done.actionsDone == 2)
        #expect(AgyTaskEvents.outcome(Self.report(.unconfirmed, answer: "I think so")).state == .unverified)
        let stopped = AgyTaskEvents.outcome(Self.report(.stopped, answer: "half"))
        #expect(stopped.state == .stopped && stopped.summary == nil)
        let foreign = AgyTaskEvents.outcome(Self.report(.failed(.foreignTool("shell"))))
        #expect(foreign.state == .failed && foreign.failure == .denied)
        #expect(AgyTaskEvents.outcome(Self.report(.failed(.signedOut))).failure == .permissionMissing)
    }

    /// A whole run with the fake agy, as the island would end it.
    @Test func aFakeAgyRunEndsTheIslandTaskAsDone() async throws {
        let o = try await AgyRunTests.run(.search)
        defer { Task { await AgyRunTests.cleanUp(o) } }
        let finished = o.events.flatMap { AgyTaskEvents.map($0).events }.compactMap { e -> TaskOutcome? in
            if case .finished(let out) = e { out } else { nil }
        }
        #expect(finished.count == 1)
        #expect(finished.first?.state == .done)
        #expect(finished.first?.actionsDone == 2, "two act calls ran")
        #expect(finished.first?.summary?.contains("Jev Park") == true)
    }
}
