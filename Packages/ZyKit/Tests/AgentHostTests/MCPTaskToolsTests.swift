import AppCore
import Foundation
import TestSupport
import Testing

@testable import AgentHost

/// `zydive_run_task`, `zydive_task_status` and `zydive_stop`: other AI
/// tools may hand the app a whole task, in the user's mode (or a dry run),
/// only while nothing else runs, and see and stop only their own tasks. A
/// run this app hosts (agy) never gets them.
@Suite(.serialized) struct MCPTaskToolsTests {
    /// The app as the tools see it: records what was started, and lets the
    /// test play the task's events.
    final class FakeStarter: ExternalTaskStarter, @unchecked Sendable {
        struct Started: Sendable {
            let text: String
            let mode: RunMode
            let origin: RequestOrigin
        }

        let state = Locked<(started: [Started], stops: Int, sink: AsyncStream<EngineEvent>.Continuation?, answer: Int)>(
            ([], 0, nil, 0))

        /// 0: starts; 1: busy; 2: unavailable.
        func answer(_ n: Int) { state.withLock { $0.answer = n } }

        func startTask(_ text: String, mode: RunMode, origin: RequestOrigin) async -> ExternalTaskLaunch {
            let answer = state.withLock { $0.answer }
            if answer == 1 { return .busy }
            if answer == 2 { return .unavailable }
            let (stream, sink) = AsyncStream<EngineEvent>.makeStream()
            state.withLock {
                $0.started.append(Started(text: text, mode: mode, origin: origin))
                $0.sink = sink
            }
            sink.yield(.state(.starting))
            return .started(stream)
        }

        func stopTask() async {
            let sink = state.withLock { s -> AsyncStream<EngineEvent>.Continuation? in
                s.stops += 1
                return s.sink
            }
            sink?.yield(.finished(TaskOutcome(state: .stopped, summary: nil, failure: .cancelled)))
            sink?.finish()
        }

        func emit(_ e: EngineEvent) { _ = state.withLock { $0.sink }?.yield(e) }
        func end() { state.withLock { $0.sink }?.finish() }
        var started: [Started] { state.withLock { $0.started } }
        var stops: Int { state.withLock { $0.stops } }
    }

    static func rig(_ starter: FakeStarter, mode: RunMode = .background) async -> MCPRig {
        let rig = MCPRig(mode: mode, hosted: HostedAccess(lineage: { _, _ in true }))
        let modeNow = mode
        await rig.host.setTasks(ExternalTasks(starter: starter, mode: { modeNow }, isStopped: { rig.stopSwitch.isStopped }))
        return rig
    }

    static func toolNames(_ reply: [String: Any]?) -> Set<String> {
        Set(((reply?.result?["tools"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String })
    }

    static func field(_ text: String, _ name: String) -> String? {
        text.split(separator: "\n").first { $0.hasPrefix("\(name): ") }.map { String($0.dropFirst(name.count + 2)) }
    }

    @Test func otherToolsGetTheTaskToolsAndAHostedRunDoesNot() async throws {
        let starter = FakeStarter()
        try await withRig(await Self.rig(starter)) { rig in
            let token = try await rig.start()
            let tool = try MiniClient(path: rig.socketPath)
            tool.hello(token: token)
            let names = Self.toolNames(await tool.reply(tool.send("tools/list", modern: true)))
            #expect(names.isSuperset(of: ["zydive_run_task", "zydive_task_status", "zydive_stop"]))

            let ticket = try await rig.host.openHosted(label: "Antigravity", imagesShown: true)
            await rig.host.bindHosted(ticket.id, root: 4321)
            let hosted = try MiniClient(path: rig.socketPath)
            hosted.hello(token: ticket.reference)
            let hostedNames = Self.toolNames(await hosted.reply(hosted.send("tools/list", modern: true)))
            #expect(hostedNames == MCPTools.names)
            let refused = await hosted.reply(hosted.call("zydive_run_task", ["task": "anything"]))
            #expect(refused?.errorCode == -32602, "not a tool for a hosted run")
            #expect(starter.started.isEmpty)
            await rig.host.closeHosted(ticket.id)
        }
    }

    @Test func withoutTheAppsTaskRunnerTheToolsAreNotOffered() async throws {
        try await withRig(MCPRig()) { rig in
            let token = try await rig.start()
            let tool = try MiniClient(path: rig.socketPath)
            tool.hello(token: token)
            #expect(Self.toolNames(await tool.reply(tool.send("tools/list", modern: true))) == MCPTools.names)
        }
    }

    @Test func aTaskRunsInTheUsersModeAsTheToolsNeverAsTheUsers() async throws {
        let starter = FakeStarter()
        try await withRig(await Self.rig(starter, mode: .takeover)) { rig in
            let token = try await rig.start(label: "Helper")
            let tool = try MiniClient(path: rig.socketPath)
            tool.hello(token: token)
            let reply = try #require(await tool.reply(tool.call("zydive_run_task", ["task": "Sort the downloads"])))
            #expect(!reply.isError)
            let started = try #require(starter.started.first)
            #expect(started.text == "Sort the downloads")
            #expect(started.mode == .takeover, "the user's mode")
            #expect(started.origin == .externalTool(name: "Helper"))
            #expect(!started.origin.speaksForUser)
            #expect(Self.field(reply.text, "state") == "starting")

            // A second task while it runs: refused, nothing more starts.
            let busy = try #require(await tool.reply(tool.call("zydive_run_task", ["task": "Another"])))
            #expect(busy.isError)
            #expect(starter.started.count == 1)

            // Progress and the end.
            let id = try #require(Self.field(reply.text, "id"))
            starter.emit(.state(.working))
            starter.emit(.confirm(ConfirmRequest.sample))
            var status = try #require(await tool.reply(tool.call("zydive_task_status", ["id": id])))
            for _ in 0..<200 where Self.field(status.text, "state") != "waiting_for_user" {
                try? await Task.sleep(for: .milliseconds(5))
                status = try #require(await tool.reply(tool.call("zydive_task_status", ["id": id])))
            }
            #expect(Self.field(status.text, "state") == "waiting_for_user")
            starter.emit(.step(StepUpdate(id: 1, text: "click", status: .done)))
            starter.emit(.finished(TaskOutcome(state: .unverified, summary: "Sorted 4 files", failure: nil)))
            starter.end()
            for _ in 0..<200 where Self.field(status.text, "state") != "unverified" {
                try? await Task.sleep(for: .milliseconds(5))
                status = try #require(await tool.reply(tool.call("zydive_task_status", ["id": id])))
            }
            #expect(Self.field(status.text, "state") == "unverified")
            #expect(status.text.contains("not confirmed"))
            #expect(Self.field(status.text, "actions done") == "1")
            // Now another task may start.
            let next = try #require(await tool.reply(tool.call("zydive_run_task", ["task": "Next"])))
            #expect(!next.isError)
        }
    }

    @Test func aToolMayOnlyAskForADryRunOnTop() async throws {
        let starter = FakeStarter()
        try await withRig(await Self.rig(starter, mode: .background)) { rig in
            let token = try await rig.start()
            let tool = try MiniClient(path: rig.socketPath)
            tool.hello(token: token)
            _ = await tool.reply(tool.call("zydive_run_task", ["task": "Look around", "dry_run": true]))
            #expect(starter.started.first?.mode == .dryRun)
            starter.end()
            // No way to pick another mode.
            let other = try #require(
                await tool.reply(tool.call("zydive_run_task", ["task": "x", "mode": "takeover"])))
            #expect(other.isError)
            #expect(other.text.contains("unknown argument mode"))
        }
    }

    @Test func aToolSeesAndStopsOnlyItsOwnTasks() async throws {
        let starter = FakeStarter()
        try await withRig(await Self.rig(starter)) { rig in
            let token = try await rig.start(label: "Mine")
            let other = try await rig.tokens.issue(label: "Theirs").token
            let mine = try MiniClient(path: rig.socketPath)
            mine.hello(token: token)
            let theirs = try MiniClient(path: rig.socketPath)
            theirs.hello(token: other)
            let reply = try #require(await mine.reply(mine.call("zydive_run_task", ["task": "Tidy"])))
            let id = try #require(Self.field(reply.text, "id"))

            let peek = try #require(await theirs.reply(theirs.call("zydive_task_status", ["id": id])))
            #expect(peek.isError)
            let stopThem = try #require(await theirs.reply(theirs.call("zydive_stop", ["id": id])))
            #expect(stopThem.isError)
            #expect(starter.stops == 0)

            let stopped = try #require(await mine.reply(mine.call("zydive_stop", ["id": id])))
            #expect(!stopped.isError)
            #expect(starter.stops == 1)
            let bad = try #require(await mine.reply(mine.call("zydive_task_status", ["id": "not-an-id"])))
            #expect(bad.isError)
        }
    }

    @Test func nothingStartsWhileTheAppIsBusyStoppedOrWithoutAModel() async throws {
        let starter = FakeStarter()
        try await withRig(await Self.rig(starter)) { rig in
            let token = try await rig.start()
            let tool = try MiniClient(path: rig.socketPath)
            tool.hello(token: token)
            starter.answer(1)
            #expect(try #require(await tool.reply(tool.call("zydive_run_task", ["task": "a"]))).text.contains("busy"))
            starter.answer(2)
            #expect(try #require(await tool.reply(tool.call("zydive_run_task", ["task": "a"]))).isError)
            starter.answer(0)
            await rig.stopSwitch.trip(.stopButton)?.value
            let stopped = try #require(await tool.reply(tool.call("zydive_run_task", ["task": "a"])))
            #expect(stopped.isError)
            #expect(starter.started.isEmpty)
        }
    }
}

extension ConfirmRequest {
    static var sample: ConfirmRequest {
        ConfirmRequest(
            kind: .other, reason: .externalRequest, title: LocalizedText("island.confirm.other.titleBare"),
            consequence: LocalizedText("island.confirm.other.consequence"),
            allowLabel: LocalizedText("island.confirm.other.allow"), refuseLabel: LocalizedText("island.confirm.other.refuse"),
            target: "", appName: nil, preview: nil, aiNote: nil, deadline: 30, timeout: 30)
    }
}
