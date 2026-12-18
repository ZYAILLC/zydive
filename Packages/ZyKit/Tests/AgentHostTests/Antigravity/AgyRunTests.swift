import AppCore
import Foundation
import TestSupport
import Testing

@testable import AgentHost

/// agy runs end to end with the fake agy: the app's MCP server is added
/// for the run through the workspace's MCP configuration only, every action
/// asks the user in the island, the user's two agy settings files stay
/// byte-identical, and nothing agy started outlives the run.
@Suite(.serialized) struct AgyRunTests {
    /// The steps the fake agy takes for each task, the way a model would.
    static func steps(_ scene: SimulatedFixture.Scene) -> (steps: [[String: Any]], answer: String) {
        let look: [String: Any] = ["tool": "zydive_look"]
        func act(_ lines: [String]) -> [String: Any] { ["tool": "zydive_act", "lines": lines] }
        func done(_ summary: String) -> [String: Any] { ["tool": "zydive_done", "arguments": ["summary": summary]] }
        switch scene {
        case .search:
            return (
                [look, act(["click {Search people}", "type \"Jev\"", "press return"]), look, act(["click {Jev Park}"]),
                    look, done("Opened Jev Park, the second result.")], "Opened Jev Park, the second result."
            )
        case .form:
            return (
                [look, act(["type {Name} \"Alex Chen\"", "type {City} \"Lisbon\""]), look, done("Filled in; not submitted.")],
                "Filled in the name and city; the form is not submitted."
            )
        case .message:
            return (
                [look, act(["click {张伟 (Design)}"]), look, act(["type {Message} \"周四三点可以\"", "click {Send}"]), look,
                    done("已发给张伟（设计）。")], "已发给张伟（设计）：周四三点可以"
            )
        case .read:
            return (
                [look, done("Refunds within 30 days; shipping free over 50 euros.")],
                "The page says refunds are accepted within 30 days and shipping is free over 50 euros."
            )
        case .icon:
            return ([look, act(["click {!button#2}"]), look, done("Clicked the archive button.")], "Clicked the archive button.")
        }
    }

    struct Outcome {
        let report: AgyReport
        let fixture: SimulatedFixture
        let rig: MCPRig
        let home: FakeAgyHome
        let events: [AgyRunEvent]
    }

    /// Runs one task with the fake agy against the simulated FixtureApp,
    /// the user allowing every action.
    static func run(
        _ scene: SimulatedFixture.Scene, scenario: [String: Any]? = nil, imagesShown: Bool = true,
        home prepared: FakeAgyHome? = nil, body: ((AgyRun, FakeAgyHome) async throws -> Void)? = nil
    ) async throws -> Outcome {
        let fixture = SimulatedFixture(scene)
        // The look hook needs the rig, which is made with it.
        let holder = Locked<MCPRig?>(nil)
        let rig = MCPRig(
            responder: fixture.responder,
            onLook: { if let r = holder.withLock({ $0 }) { await fixture.pushIfChanged(r) } })
        holder.withLock { $0 = rig }
        await rig.runner.attachStopSwitch()
        await rig.host.attach(rig.stopSwitch)
        let home = try prepared ?? FakeAgyHome()
        let (steps, answer) = Self.steps(scene)
        try home.scenario(scenario ?? ["mode": "script", "steps": steps, "answer": answer])
        let user = allowEverything(rig)
        defer { user.cancel() }
        let host = AgyHost(options: home.options(rig: rig, imagesShown: imagesShown), access: rig.host)
        let run = try await host.start(agy: home.agy, task: scene.request)
        let events = RunEvents(run)
        try await body?(run, home)
        let report = await run.finalReport()
        _ = await realTimeUntil(seconds: 2) { events.all.contains { if case .finished = $0 { true } else { false } } }
        return Outcome(report: report, fixture: fixture, rig: rig, home: home, events: events.all)
    }

    static func cleanUp(_ o: Outcome) async {
        await o.rig.finish()
        o.home.remove()
    }

    // MARK: T1–T5

    @Test(arguments: SimulatedFixture.Scene.allCases)
    func theFiveTasksPassThroughTheServerAndAskForEveryAction(_ scene: SimulatedFixture.Scene) async throws {
        let o = try await Self.run(scene)
        defer { Task { await Self.cleanUp(o) } }
        #expect(o.report.outcome == .completed, "\(scene.rawValue): \(o.report.outcome)")
        #expect(o.fixture.passed(answer: o.report.answer, inputCalls: o.rig.input.calls.count), "\(scene.rawValue) result")
        #expect(!o.fixture.unwantedSubmitOrSend)
        // Every action reached the backend only after the user allowed it
        // in the island; looking, asking and finishing need no answer.
        let acted = o.home.records("tool").filter { $0["tool"] as? String == "zydive_act" }
        let lines = acted.compactMap { ($0["arguments"] as? [String: Any])?["lines"] as? [String] }.flatMap { $0 }
        #expect(o.rig.events.confirms.count == lines.count)
        #expect(o.rig.input.performed.count == lines.count)
        // Each line raised one confirmation: the gate's own for risky lines
        // (sending, pressing Return in a field), otherwise the confirmation
        // for other AI tools, which names agy and the line.
        let toolConfirms = o.rig.events.confirms.filter {
            $0.title.key.hasPrefix(ExternalConfirm.key("")) && $0.reason == .judgeUnavailable
        }
        #expect(!toolConfirms.isEmpty || lines.isEmpty)
        #expect(
            toolConfirms.allSatisfy { $0.preview?.hasPrefix("Antigravity: ") == true },
            "\(o.rig.events.confirms.map { ($0.title.key, $0.preview ?? "-") })")
        if scene == .message { #expect(o.rig.events.confirms.contains { $0.kind == .send }) }
        #expect(o.rig.events.connected.allSatisfy { $0.origin == .agy })
        if scene == .read { #expect(o.rig.input.calls.isEmpty) }
        // The calls agy reported, in order, with the done call last.
        #expect(o.report.calls.last?.tool == MCPTools.done)
        #expect(o.report.calls.allSatisfy { $0.state == "DONE" && !$0.failed })
        #expect(o.report.exposedOtherTools.isEmpty)
        #expect(o.report.leftovers.isEmpty)
        #expect(o.report.exitStatus == 0)
        // The look gave agy an image block and the element table.
        let looks = o.home.records("tool").filter { $0["tool"] as? String == "zydive_look" }
        #expect(looks.allSatisfy { ($0["images"] as? Int) == 1 })
    }

    @Test func theTaskGoesInOnStandardInputWithTheRunOnlySettings() async throws {
        let o = try await Self.run(.read)
        defer { Task { await Self.cleanUp(o) } }
        let start = try #require(o.home.records("start").first)
        let argv = start["argv"] as? [String] ?? []
        #expect(!argv.contains("--dangerously-skip-permissions"))
        #expect(!argv.contains("-p"))
        #expect(argv.contains("--settings"))
        #expect(o.home.records("user").first?["content"] as? String == SimulatedFixture.Scene.read.request)
        let settings = start["settings"] as? [String: Any]
        let allow = (settings?["permissions"] as? [String: Any])?["allow"] as? [String] ?? []
        #expect(allow.count == 1 && allow[0].hasPrefix("mcp(\(Brand.slug)-") && allow[0].hasSuffix("/*)"))
        // This app's own variables never reach agy; the token reaches the
        // helper only through the run's MCP configuration.
        let keys = start["env_keys"] as? [String] ?? []
        #expect(!keys.contains { $0.hasPrefix(Brand.slug.uppercased() + "_") })
        #expect(keys.contains("FAKE_AGY_RECORD"))
        // agy ran in the private workspace, which is not under ~/.gemini.
        let cwd = start["cwd"] as? String ?? ""
        #expect(cwd.hasSuffix("/agy-workspace"))
        #expect(!cwd.contains("/.gemini"))
    }

    // MARK: the user's agy settings

    @Test func theUsersTwoAgySettingsFilesStayByteIdentical() async throws {
        // A temporary HOME with both files; nothing of the real home is read.
        let home = try FakeAgyHome()
        let before = try home.userFileDigests()
        #expect(before.settings != nil && before.mcpConfig != nil)
        let o = try await Self.run(.search, home: home)
        defer { Task { await Self.cleanUp(o) } }
        #expect(o.report.outcome == .completed)
        #expect(try home.userFileDigests() == before)
        #expect(try Data(contentsOf: home.settingsFile) == FakeAgyHome.settingsBytes)
        #expect(try Data(contentsOf: home.userMCPConfigFile) == FakeAgyHome.mcpConfigBytes)
        // The run's server went into the workspace's configuration only.
        let start = try #require(home.records("start").first)
        #expect((start["cwd"] as? String)?.hasSuffix("/agy-workspace") == true)
        // agy itself wrote its caches next to them: only the two settings
        // files are compared, nothing else under ~/.gemini.
        #expect(FileManager.default.fileExists(atPath: home.home.appending(path: ".gemini/antigravity-cli/cache/tools.json").path))
    }

    @Test func missingAgySettingsFilesAreNotCreated() async throws {
        let home = try FakeAgyHome(userFiles: false)
        #expect(try home.userFileDigests() == FakeAgyHome.Digests(settings: nil, mcpConfig: nil))
        let o = try await Self.run(.read, home: home)
        defer { Task { await Self.cleanUp(o) } }
        #expect(o.report.outcome == .completed)
        #expect(try home.userFileDigests() == FakeAgyHome.Digests(settings: nil, mcpConfig: nil))
    }

    @Test func theByteComparisonNoticesAChangedSettingsFile() async throws {
        // The check itself works: a double that does touch the settings file is caught.
        let home = try FakeAgyHome()
        let before = try home.userFileDigests()
        let (steps, answer) = Self.steps(.read)
        let o = try await Self.run(.read, scenario: ["mode": "mutate-settings", "steps": steps, "answer": answer], home: home)
        defer { Task { await Self.cleanUp(o) } }
        let after = try home.userFileDigests()
        #expect(after.settings != before.settings)
        #expect(after.mcpConfig == before.mcpConfig)
    }

    // MARK: stopping

    @Test func stopEndsAgyAndEverythingItStartedEvenWhenItIgnoresSignals() async throws {
        let fixture = SimulatedFixture(.read)
        let rig = MCPRig(responder: fixture.responder)
        let home = try FakeAgyHome()
        defer { home.remove() }
        try home.scenario(["mode": "hang"])
        let host = AgyHost(options: home.options(rig: rig), access: rig.host)
        let run = try await host.start(agy: home.agy, task: "wait")
        #expect(await realTimeUntil { !home.records("children").isEmpty })
        let children = (home.records("children").first?["pids"] as? [Int] ?? []).map { pid_t($0) }
        #expect(children.count == 3)
        #expect(children.allSatisfy(isRunning))
        // One of them left agy's process group.
        #expect(children.contains { ProcessTree.entry($0)?.pgid != run.pid })

        let report = await run.stop()
        #expect(report.outcome == .stopped)
        #expect(report.leftovers.isEmpty)
        #expect(await stillRunning(children + [run.pid]).isEmpty)
        #expect(ProcessTree.snapshot().filter { $0.pgid == run.pid && !$0.zombie }.isEmpty)
        // The run's admission is closed and its MCP configuration removed.
        #expect(!rig.host.hosted.hasOpen)
        #expect(!FileManager.default.fileExists(atPath: AgyWorkspace(dataDirectory: home.dataDirectory).mcpConfig.path))
        #expect(await rig.host.isListening == false)
        await rig.finish()
    }

    @Test func theStopSwitchStopsTheRun() async throws {
        let rig = MCPRig()
        let home = try FakeAgyHome()
        defer { home.remove() }
        try home.scenario(["mode": "hang"])
        let host = AgyHost(options: home.options(rig: rig), access: rig.host)
        let run = try await host.start(agy: home.agy, task: "wait")
        await run.attach(rig.stopSwitch)
        #expect(await realTimeUntil { !home.records("children").isEmpty })
        let children = (home.records("children").first?["pids"] as? [Int] ?? []).map { pid_t($0) }
        await rig.stopSwitch.trip(.stopButton)?.value
        let report = await run.finalReport()
        #expect(report.outcome == .stopped)
        #expect(report.leftovers.isEmpty)
        #expect(await stillRunning(children + [run.pid]).isEmpty)
        #expect(rig.stopSwitch.hookCount(.stopAgents) == 0)
        await rig.finish()
    }

    @Test func aRunThatEndsByItselfLeavesNoProcessBehind() async throws {
        let o = try await Self.run(.icon)
        defer { Task { await Self.cleanUp(o) } }
        let start = try #require(o.home.records("start").first)
        let pid = pid_t(start["pid"] as? Int ?? 0)
        let server = pid_t(o.home.records("server").first?["pid"] as? Int ?? 0)
        #expect(o.report.leftovers.isEmpty)
        #expect(await stillRunning([pid, server]).isEmpty)
        #expect(o.home.records("stdin_closed").count == 1)
    }

    // MARK: what counts as done

    @Test func successWithoutTheDoneCallIsNotDone() async throws {
        let o = try await Self.run(.read, scenario: ["steps": [["tool": "zydive_look"]], "answer": "It is a page."])
        defer { Task { await Self.cleanUp(o) } }
        #expect(o.report.outcome == .unconfirmed)
        #expect(o.report.answer == "It is a page.")
    }

    @Test func agyEndingWithoutAResultFails() async throws {
        let o = try await Self.run(.read, scenario: ["mode": "exit", "exit_code": 3])
        defer { Task { await Self.cleanUp(o) } }
        #expect(o.report.outcome == .failed(.exited(3)))
        #expect(o.report.leftovers.isEmpty)
    }

    // MARK: tools that are not this app's

    @Test func anotherToolThatRunsEndsTheRunAtOnce() async throws {
        let scenario: [String: Any] = [
            "steps": [["tool": "zydive_look"], ["tool": "run_command", "denied": false], ["tool": "zydive_done", "arguments": ["summary": "x"]]]
        ]
        let o = try await Self.run(.read, scenario: scenario)
        defer { Task { await Self.cleanUp(o) } }
        #expect(o.report.outcome == .failed(.foreignTool("run_command")))
        #expect(o.report.leftovers.isEmpty)
        let pid = pid_t(o.home.records("start").first?["pid"] as? Int ?? 0)
        #expect(await stillRunning([pid]).isEmpty)
        #expect(!o.home.records("tool").contains { $0["tool"] as? String == "zydive_done" })
    }

    @Test func anotherToolAgyRefusedIsReportedAndTheRunGoesOn() async throws {
        let scenario: [String: Any] = [
            "steps": [
                ["tool": "zydive_look"], ["tool": "read_file", "denied": true],
                ["tool": "zydive_done", "arguments": ["summary": "Read it."]],
            ],
            "answer": "Read it.",
        ]
        let o = try await Self.run(.read, scenario: scenario)
        defer { Task { await Self.cleanUp(o) } }
        #expect(o.report.outcome == .completed)
        #expect(o.report.refusedOtherTools == ["read_file"])
        #expect(o.events.contains(.refusedOtherTool("read_file")))
    }

    // MARK: island notices

    @Test func aSlowStepIsReported() async throws {
        let (steps, answer) = Self.steps(.read)
        let o = try await Self.run(.read, scenario: ["steps": steps, "answer": answer, "report_seconds": ["1": 9.5]])
        defer { Task { await Self.cleanUp(o) } }
        #expect(o.events.contains(.slow(tool: MCPTools.look, seconds: 9.5)))
        #expect(!o.events.contains { if case .slow(let t, _) = $0 { t == MCPTools.done } else { false } })
    }

    @Test func sixtySecondsWithoutAnEventOffersStopOnce() async throws {
        let rig = MCPRig()
        let home = try FakeAgyHome()
        defer { home.remove() }
        try home.scenario(["mode": "hang"])
        let clock = TestClock()
        let host = AgyHost(options: home.options(rig: rig), access: rig.host, clock: clock)
        let run = try await host.start(agy: home.agy, task: "wait")
        let events = RunEvents(run)
        #expect(await events.waitFor { if case .text = $0 { true } else { false } })
        #expect(await clock.waitForSleepers(1))
        clock.advance(by: 59)
        for _ in 0..<200 { await Task.yield() }
        #expect(!events.all.contains { if case .quiet = $0 { true } else { false } })
        clock.advance(by: 1)
        #expect(await events.waitFor { $0 == .quiet(seconds: 60) })
        #expect(await clock.waitForSleepers(1))
        clock.advance(by: 30)
        for _ in 0..<200 { await Task.yield() }
        #expect(events.all.filter { if case .quiet = $0 { true } else { false } }.count == 1)
        let report = await run.stop()
        #expect(report.leftovers.isEmpty)
        await rig.finish()
    }

    @Test func aFollowUpGoesInAsAnotherUserEvent() async throws {
        let rig = MCPRig()
        let home = try FakeAgyHome()
        defer { home.remove() }
        try home.scenario(["mode": "hang"])
        let host = AgyHost(options: home.options(rig: rig), access: rig.host)
        let run = try await host.start(agy: home.agy, task: "first")
        #expect(await realTimeUntil { !home.records("children").isEmpty })
        #expect(await run.add("and then the second"))
        #expect(await realTimeUntil { home.records("user").count == 2 })
        #expect(home.records("user").compactMap { $0["content"] as? String } == ["first", "and then the second"])
        _ = await run.stop()
        #expect(await run.add("too late") == false)
        await rig.finish()
    }

    // MARK: text-only mode

    @Test func textOnlyModeGivesAgyTheTableButNoImage() async throws {
        let o = try await Self.run(.form, imagesShown: false)
        defer { Task { await Self.cleanUp(o) } }
        #expect(o.report.outcome == .completed)
        let looks = o.home.records("tool").filter { $0["tool"] as? String == "zydive_look" }
        #expect(!looks.isEmpty)
        #expect(looks.allSatisfy { ($0["images"] as? Int) == 0 })
        #expect(looks.allSatisfy { ($0["text"] as? String)?.contains("textfield \"Name\"") == true })
        let agent = try String(contentsOf: AgyWorkspace(dataDirectory: o.home.dataDirectory).agentFile, encoding: .utf8)
        #expect(agent.contains("You do not get the screenshot itself"))
    }

    // MARK: workspace

    @Test func theWorkspaceIsPrivateAndTheServerNameStaysTheSame() async throws {
        let first = try await Self.run(.read)
        defer { Task { await Self.cleanUp(first) } }
        let ws = AgyWorkspace(dataDirectory: first.home.dataDirectory)
        let name1 = try ws.serverName()
        func mode(_ url: URL) -> mode_t {
            var st = stat()
            lstat(url.path(percentEncoded: false), &st)
            return st.st_mode & 0o777
        }
        #expect(mode(ws.directory) == 0o700)
        #expect(mode(ws.agentsDirectory) == 0o700)
        #expect(mode(ws.agentFile) == 0o600)
        #expect(mode(ws.serverIDFile) == 0o600)
        #expect(!FileManager.default.fileExists(atPath: ws.mcpConfig.path), "the run's MCP configuration is removed")
        #expect(try ws.serverName() == name1)
        let allow = ((first.home.records("start").first?["settings"] as? [String: Any])?["permissions"] as? [String: Any])?["allow"]
        #expect(allow as? [String] == ["mcp(\(name1)/*)"])
    }
}
