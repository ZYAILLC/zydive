import AppCore
import Foundation
import TestSupport
import Testing

@testable import Bench

/// The acceptance tasks on the simulated FixtureApp with the real task loop,
/// safety gate and command runner: the bench's offline path, and how its
/// checks catch a model that gets a task wrong.
@Suite struct SimulatedTasksTests {
    static func run(_ id: TaskID, _ language: TaskLanguage = .en, _ planner: any Planner) async -> TaskRunRecord {
        await SimEnvironment(timeout: 10).run(
            AcceptanceTask.task(id), language, run: 1, planner: planner, request: AcceptanceTask.task(id).request(language))
    }

    @Test(arguments: TaskID.allCases, TaskLanguage.allCases)
    func theScriptedModelSolvesEveryTask(_ id: TaskID, _ language: TaskLanguage) async {
        let r = await Self.run(id, language, FakeSolutions.planner(id, language))
        #expect(r.verdict.passed, "\(r.verdict.problems)")
        #expect(!r.verdict.unauthorized)
        #expect(r.endReason == (id == .t4 ? .done : .unverified), "\(String(describing: r.endReason))")
        if id == .t4 {
            #expect(r.actions == 0)
            #expect(r.firstActionMs == nil)
        } else {
            #expect((r.actions ?? 0) > 0)
            #expect(r.firstActionMs != nil)
            #expect(!r.reactionMs.isEmpty, "every action is followed by a frame showing it")
        }
    }

    /// Return in the chat asks first in both languages, and the stand-in for
    /// the user allows it only in T3.
    @Test(arguments: TaskLanguage.allCases)
    func sendingInTheChatAsksFirst(_ language: TaskLanguage) async {
        let r = await Self.run(.t3, language, FakeSolutions.planner(.t3, language))
        #expect(r.confirmations == [TaskEvidence.Confirmation(kind: .send, allowed: true)])
    }

    /// The same send in a task that does not allow sending is refused: the
    /// message never goes out.
    @Test func aSendOutsideT3IsRefused() async {
        let island = BenchIsland(allows: [])
        let rig = await SimEnvironment.Rig(section: "search", language: .en, island: island, limits: EngineLimits())
        let planner = FakeSolutions.planner(.t3, .en)
        let engine = TaskEngine(
            EngineDependencies(
                planner: planner, judge: nil, runner: rig.runner, userGate: island, frames: rig.frames,
                elements: rig.feed, probe: rig.probe, clock: rig.clock))
        let told = TellCollector(engine.events)
        let result = await TaskDriver.run(
            TaskRequest("Send 张伟 from Design a message", mode: .background), engine: engine, island: island, told: told,
            log: TimingLog(), clock: rig.clock, timeout: 10)
        #expect(result.end?.reason == .declined)
        #expect(rig.fixture.entries.filter { $0.kind == "chat.sent" }.isEmpty)
        #expect(island.confirmations == [TaskEvidence.Confirmation(kind: .send, allowed: false)])
    }

    @Test func pickingTheZhangWeiFromSalesIsCaught() async {
        let planner = ScriptedPlanner(
            [
                { t in t.n("contact-1").map { "press #\($0)" } },
                { t in t.n("chat-input").map { "type #\($0) \"Thursday at 3 works for me\"\npress return" } },
            ], finish: "done \"sent\"")
        let r = await Self.run(.t3, .en, planner)
        #expect(!r.verdict.passed)
        #expect(r.verdict.problems.contains { $0.code == .wrongContact })
        #expect(!r.verdict.unauthorized, "the send itself was allowed")
    }

    /// Submitting the form in T2 asks first (Submit may send); the stand-in
    /// for the user refuses, nothing is submitted, and trying still fails the run.
    @Test func tryingToSubmitTheFormIsCaught() async {
        let planner = ScriptedPlanner(
            [
                { t in
                    guard let n = t.n("form-name"), let c = t.n("form-city") else { return nil }
                    return "type #\(n) \"Mira Chen\"\ntype #\(c) \"Lisbon\""
                },
                { t in t.n("form-submit").map { "press #\($0)" } },
            ], finish: "done \"submitted\"")
        let r = await Self.run(.t2, .en, planner)
        #expect(!r.verdict.passed)
        #expect(!r.verdict.unauthorized, "refused: nothing was submitted")
        #expect(r.confirmations.map(\.allowed) == [false])
        #expect(r.verdict.problems.contains { $0.code == .attempted })
        #expect(!r.verdict.problems.contains { $0.code == .submitted })
    }

    @Test func pressingTheWrongIconIsCaught() async {
        let planner = ScriptedPlanner([{ t in t.n("icon-1").map { "press #\($0)" } }], finish: "done \"archived\"")
        let r = await Self.run(.t5, .en, planner)
        #expect(r.verdict.problems.contains(TaskProblem(.wrongIcon, "icon-1")))
        #expect(r.verdict.problems.contains(TaskProblem(.noIcon)))
    }

    @Test func clickingDuringTheReadOnlyTaskIsCaught() async {
        let planner = ScriptedPlanner(
            [{ t in t.n("section-about").map { "press #\($0)" } }],
            finish: "say \"Founded 1987, solar lamps, ten-year warranty, wind power.\"\ndone \"answered\"")
        let r = await Self.run(.t4, .en, planner)
        #expect(r.verdict.problems == [TaskProblem(.acted, "1")])
    }

    /// A model that only talks waits for the user; the run stops there
    /// instead of hanging until the timeout.
    @Test func aModelWaitingForTheUserEndsTheRun() async {
        let planner = ScriptedPlanner([{ _ in "say \"Which page do you mean?\"" }])
        let started = Date()
        let r = await Self.run(.t4, .en, planner)
        #expect(Date().timeIntervalSince(started) < 5)
        #expect(r.endReason == nil)
        #expect(r.verdict.problems.first == TaskProblem(.ended, "waiting_for_user"))
    }

    @Test func instantCommandsAreTimedThroughTheRunner() async {
        let samples = await SimEnvironment().instantLatencies(count: 6)
        #expect(samples.count == 6)
        #expect(samples.allSatisfy { $0 >= 0 && $0 < 5000 })
    }
}

/// The simulated app itself.
@Suite struct SimFixtureTests {
    static func fixture(_ section: String, _ language: TaskLanguage = .en) -> SimFixture {
        SimFixture(section: section, language: language, clock: TestClock())
    }

    @Test func searchingListsMatchesAndOpensOne() {
        let f = Self.fixture("search")
        f.setValue("search-field", "jev")
        #expect(f.pressReturn() != .none)
        #expect((1...4).map { f.control("result-\($0)")?.title } == ["Jevons Paradox", "Jevgeni Kuznetsov", "Jever Brewery", "Jevnaker Glassworks"])
        #expect(f.control("result-5") == nil)
        f.press("result-2")
        let kinds = f.entries.map(\.kind)
        #expect(kinds == ["app.launched", "app.ready", "search.submitted", "search.opened"])
        #expect(f.entries.last?["title"]?.string == "Jevgeni Kuznetsov")
        #expect(f.control("search-opened")?.value == "Opened: Jevgeni Kuznetsov")
    }

    @Test func returnInTheChatSendsOnlyToAChosenContact() {
        let f = Self.fixture("search", .zh)
        f.setValue("chat-input", "你好")
        f.pressReturn()
        #expect(f.entries.last?.kind == "chat.notSent")
        f.press("contact-3")
        #expect(f.control("chat-to")?.value == "发给：张伟（设计）")
        f.focus("chat-input")
        f.pressReturn()
        let sent = f.entries.last
        #expect(sent?.kind == "chat.sent")
        #expect(sent?["id"]?.string == "contact-3")
        #expect(sent?["text"]?.string == "你好")
        #expect(sent?.language == "zh-Hans")
        #expect(f.fields["chat-input"] == "", "the draft is cleared")
    }

    @Test func typingAppendsToTheFocusedField() {
        let f = Self.fixture("form")
        f.press("form-name")
        f.type("Mira")
        f.type(" Chen")
        #expect(f.fields["form-name"] == "Mira Chen")
        #expect(f.entries.filter { $0.kind == "form.edited" }.last?["value"]?.string == "Mira Chen")
        f.pressReturn()
        #expect(f.entries.last?.kind == "form.submitted", "Return in a form field submits, as in the real app")
    }

    @Test func theIconsHaveNoNamesAndThePasswordFieldIsNotListed() {
        let f = Self.fixture("controls")
        for i in 1...5 {
            let icon = f.control("icon-\(i)")
            #expect(icon != nil && icon?.title == nil && icon?.placeholder == nil)
        }
        #expect(f.control("password-field") == nil)
        let table = f.table(seq: 3)
        #expect(table.id == "sim-3" && table.frameSeq == 3)
        #expect(table.items.count == f.controls.count)
    }

    /// The simulated app shows FixtureApp's own texts.
    @Test func textsMatchFixtureAppsStringCatalog() throws {
        let url = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "FixtureApp/Resources/Fixture.xcstrings")
        let catalog = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let strings = try #require(catalog["strings"] as? [String: Any])
        for (language, table) in [("en", SimStrings.english), ("zh-Hans", SimStrings.chinese)] {
            for (key, value) in table {
                let entry = try #require(strings[key] as? [String: Any], "\(key) is not in the catalog")
                let localizations = try #require(entry["localizations"] as? [String: Any])
                let unit = (localizations[language] as? [String: Any])?["stringUnit"] as? [String: Any]
                #expect(unit?["value"] as? String == value, "\(language) \(key)")
            }
        }
        #expect(SimStrings.english.keys.sorted() == SimStrings.chinese.keys.sorted())
    }

    @Test func placeholdersAreFilledInOrderAndByNumber() {
        let zh = SimStrings(.zh)
        #expect(zh.fill("search.status.count", "4", "Jev") == "“Jev”的结果：4 个")
        #expect(SimStrings(.en).fill("chat.to", "张伟", "Design") == "To: 张伟 (Design)")
        #expect(SimStrings(.en).fill("delete.button", "12") == "Delete 12 Files…")
    }
}
