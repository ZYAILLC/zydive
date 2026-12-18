import Foundation
import Synchronization
import TestSupport
import Testing

@testable import AppCore

/// A task another AI tool asked for runs on the same loop, but its text is
/// never the user's words, and every action of it asks the user first.
@Suite struct ExternalRequestTests {
    static let tool = RequestOrigin.externalTool(name: "Helper")

    static func run(
        _ lines: [String], task: String, origin: RequestOrigin, users: ScriptedUsers = ScriptedUsers(),
        rounds: [FakeReply]? = nil
    ) async throws -> (Harness, EngineEnd?) {
        let reply = FakeReply([.text((lines + ["done \"finished\""]).joined(separator: "\n") + "\n")])
        let h = try await Harness(rounds ?? [reply], users: users)
        h.input.onPerformed { _ in await h.show(changed: Harness.small) }
        await h.show()
        #expect(await h.engine.start(TaskRequest(task, mode: .background, origin: origin)))
        let end = await h.finish()
        return (h, end)
    }

    @Test func everyActionOfAnotherToolsTaskAsksFirstEvenWhenTheRulesLetItRun() async throws {
        let lines = ["click 100 200", "scroll 640 400 0 3", "press cmd+a"]
        let (own, _) = try await Self.run(lines, task: "tidy the page", origin: .user)
        #expect(own.users.confirms.isEmpty, "the user's own task: the rules let these run")
        #expect(own.recording.performedLines == lines)

        let (h, _) = try await Self.run(lines, task: "tidy the page", origin: Self.tool)
        #expect(h.users.confirms.count == 3)
        #expect(h.users.confirms.allSatisfy { $0.reason == .externalRequest })
        #expect(h.recording.performedLines == lines, "each ran after the user allowed it")
    }

    @Test func declinedNothingOfTheToolsTaskRuns() async throws {
        let (h, end) = try await Self.run(
            ["click 100 200", "scroll 640 400 0 3"], task: "tidy the page", origin: Self.tool,
            users: ScriptedUsers(.answer(.refuse)))
        #expect(h.users.confirms.count == 1)
        #expect(h.recording.calls.isEmpty)
        #expect(end?.outcome.failure == .refused)
    }

    @Test func aWebSiteNamedInTheToolsTaskIsStillNewToIt() async throws {
        let line = "open \"https://example.com/reports\""
        let rounds: [FakeReply] = [.lines(line), .lines("done \"opened\"")]
        let (own, _) = try await Self.run(
            [], task: "Open example.com reports", origin: .user, users: ScriptedUsers(.answer(.refuse)), rounds: rounds)
        #expect(own.users.confirms.isEmpty, "named by the user: not new")
        #expect(own.recording.performedLines == [line])

        let (h, _) = try await Self.run(
            [], task: "Open example.com reports", origin: Self.tool, users: ScriptedUsers(.answer(.refuse)),
            rounds: rounds)
        #expect(h.users.confirms.first?.reason == .unfamiliarURL, "the tool's words are not the user's")
        #expect(h.users.confirms.count == 1, "asked once, for the site")
        #expect(h.recording.calls.isEmpty)
    }

    @Test func theRunnerAsksForEveryActingLineButNeverForLettingGo() async {
        let k = CommandRunnerTests.Kit()
        var context = k.context()
        context.origin = Self.tool
        #expect(context.confirmEveryAction, "follows the origin")
        for text in ["scroll 640 400 0 3", "move 10 10", "hold shift", "release shift", "release all"] {
            _ = await k.runner.run(k.line(text), context: context)
        }
        #expect(k.users.confirms.count == 3)
        #expect(k.users.confirms.allSatisfy { $0.reason == .externalRequest && $0.kind == .other })

        // A caller that asks about each line itself opts out explicitly.
        let bridge = RunContext(origin: Self.tool, mode: .background, target: CommandRunnerTests.Kit.target,
            app: Harness.finder, confirmEveryAction: false)
        _ = await k.runner.run(k.line("scroll 640 400 0 3"), context: bridge)
        #expect(k.users.confirms.count == 3)
        // The user's own lines never get the extra question.
        #expect(!RunContext(origin: .user, mode: .background).confirmEveryAction)
        #expect(!RunContext(origin: .routine, mode: .background).confirmEveryAction)
        #expect(RunContext(origin: .agy, mode: .background).confirmEveryAction)
    }

    @Test func theSiteCheckCountsOnlyTheUsersOwnWords() {
        var c = PolicyContext(origin: .user, taskText: "open example.com")
        #expect(c.userWords == "open example.com")
        for origin in [Self.tool, .agy, .liveModel] {
            c.origin = origin
            #expect(c.userWords.isEmpty)
            #expect(!origin.speaksForUser)
        }
        #expect(RequestOrigin.routine.speaksForUser)
    }

    @Test func anInstantCommandFromAnotherToolAsksToo() async throws {
        let rig = await AgentSessionTests.Rig(users: ScriptedUsers(.answer(.refuse)))
        let planner = FakePlanner([], clock: rig.clock)
        await rig.showFrame()
        var request = rig.request("scroll down", models: AgentSessionTests.models(planner))
        request.origin = Self.tool
        guard case .started(let stream, .instant) = await rig.session.start(request) else {
            Issue.record("not an instant command")
            return
        }
        _ = await rig.collect(stream)
        #expect(rig.users.confirms.count == 1)
        #expect(rig.users.confirms.first?.reason == .externalRequest)
        #expect(rig.recording.calls.isEmpty, "declined: nothing scrolled")
    }
}
