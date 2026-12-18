import Foundation
import Testing

@testable import AppCore

/// The History window's actions: selection, delete, "Run again" and
/// "Save as routine".
@MainActor @Suite struct HistoryBrowserTests {
    let clock = StepDate()

    func browser(_ records: [HistoryRecord], directory: DataDirectory? = nil) -> HistoryBrowser {
        let store = HistoryStore(directory: directory, retention: .forever, now: { [clock] in clock.now })
        for r in records { store.add(r) }
        return HistoryBrowser(store: store, routines: RoutineStore(directory: directory, now: { [clock] in clock.now }))
    }

    func three() -> [HistoryRecord] {
        [
            HistoryFixtures.record("a", at: clock.now, apps: ["Mail"]),
            HistoryFixtures.record("b", at: clock.now.addingTimeInterval(-1), apps: ["Finder"]),
            HistoryFixtures.record("c", at: clock.now.addingTimeInterval(-2), apps: ["Mail"]),
        ]
    }

    @Test func theSelectionFollowsSearchAndDeletion() throws {
        let records = three()
        let b = browser(records)
        #expect(b.selected?.request == "a")
        b.select(records[1].id)
        #expect(b.selected?.request == "b")
        // A search that hides the selection shows its first match.
        b.query = "mail"
        #expect(b.visible.map(\.request) == ["a", "c"])
        #expect(b.selected?.request == "a")
        b.query = ""
        #expect(b.selected?.request == "b")

        // Deleting the selection moves to the next one, then the one before.
        b.delete(records[1].id)
        #expect(b.selected?.request == "c")
        b.delete(records[2].id)
        #expect(b.selected?.request == "a")
        b.delete(records[0].id)
        #expect(b.selected == nil)
    }

    @Test func deleteAllEmptiesTheListAndTheSearch() {
        let b = browser(three())
        b.query = "mail"
        b.deleteAll()
        #expect(b.store.records.isEmpty)
        #expect(b.query.isEmpty)
        #expect(b.selected == nil)
    }

    @Test func runAgainStartsTheRequestAsTheUsersOwnTask() throws {
        let record = HistoryFixtures.record("Export the quote as a PDF", at: clock.now, mode: .dryRun)
        let b = browser([record])
        var started: [HistoryRerun] = []
        b.start = { started.append($0) }
        #expect(b.canRunAgain(record))
        #expect(b.runAgain(record.id))
        #expect(started.count == 1)
        #expect(started.first?.text == "Export the quote as a PDF")
        #expect(started.first?.mode == .dryRun)
        #expect(started.first?.origin == .user)
    }

    @Test func anotherToolsTaskRunsAgainOnlyWhenTheUserPresses() throws {
        let record = HistoryFixtures.record(
            "Archive the newsletter", at: clock.now, mode: .takeover, origin: .externalTool(name: "Helper"))
        var started: [HistoryRerun] = []
        let b = browser([])
        b.start = { started.append($0) }
        // Adding, loading, selecting and searching never start anything.
        b.store.add(record)
        b.store.load()
        b.select(record.id)
        b.query = "archive"
        b.opened()
        #expect(started.isEmpty)
        // The press does, still as the tool's request: its text never
        // becomes the user's words.
        #expect(b.runAgain(record.id))
        #expect(started.map(\.origin) == [.externalTool(name: "Helper")])
        #expect(started.first?.origin.speaksForUser == false)
        #expect(started.first?.text == "Archive the newsletter")
    }

    @Test func anotherToolsRequestNeverBecomesARoutine() throws {
        let record = HistoryFixtures.record("Archive the newsletter", at: clock.now, origin: .externalTool(name: "Helper"))
        let b = browser([record])
        #expect(throws: RoutineError.fromOtherTool) { try b.saveRoutine(record.id, name: "Archive") }
        #expect(b.routines.routines.isEmpty)
    }

    @Test func runAgainWaitsWhileATaskRunsAndRefusesAHiddenRequest() {
        let hidden = HistoryFixtures.record("Log in with password •••", at: clock.now, redacted: true)
        let plain = HistoryFixtures.record("Open Mail", at: clock.now.addingTimeInterval(-1))
        let b = browser([hidden, plain])
        var started = 0
        b.start = { _ in started += 1 }
        #expect(b.runAgainBlocked(hidden) == .redacted)
        #expect(!b.runAgain(hidden.id))

        var running = true
        b.busy = { running }
        #expect(b.runAgainBlocked(plain) == .taskRunning)
        #expect(!b.runAgain(plain.id))
        #expect(started == 0)
        running = false
        #expect(b.runAgainBlocked(plain) == nil)
        #expect(b.runAgain(plain.id))
        #expect(started == 1)
    }

    @Test func saveAsRoutineKeepsTheRequestAndTheStepsThatWorked() throws {
        let tmp = TempFolder()
        defer { tmp.cleanUp() }
        let directory = DataDirectory(url: tmp.sub("data"))
        let steps = [
            HistoryStep(title: HistoryText("island.step.open", ["Mail"]), status: .done, durationMs: 800),
            HistoryStep(title: HistoryText("island.step.click"), status: .failed, durationMs: nil),
            HistoryStep(title: HistoryText("island.step.press", ["⌘N"]), status: .done, durationMs: 200),
        ]
        let record = HistoryFixtures.record("Start a new mail to Lin", at: clock.now, apps: ["Mail"], steps: steps)
        let b = browser([record], directory: directory)
        let routine = try b.saveRoutine(record.id, name: "  New mail\nto Lin ")
        #expect(routine.name == "New mail to Lin")
        #expect(routine.request == "Start a new mail to Lin")
        #expect(routine.hints == [HistoryText("island.step.open", ["Mail"]), HistoryText("island.step.press", ["⌘N"])])
        #expect(b.routines.routine(from: record.id) == routine)

        let reread = RoutineStore(directory: directory)
        reread.load()
        #expect(reread.routines == [routine])
        #expect(mode(try directory.file(RoutineStore.fileName)) == 0o600)
    }
}
