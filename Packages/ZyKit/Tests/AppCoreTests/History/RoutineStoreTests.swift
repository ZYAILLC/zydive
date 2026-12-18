import Foundation
import Testing

@testable import AppCore

/// Routines saved from History: named by the user, renamed, removed; a
/// request with a hidden part is never saved.
@MainActor @Suite struct RoutineStoreTests {
    let clock = StepDate()

    func record(_ request: String, redacted: Bool = false) -> HistoryRecord {
        HistoryFixtures.record(request, at: clock.now, redacted: redacted)
    }

    @Test func namesAreCleanedAndMustBeUnique() throws {
        let s = RoutineStore(directory: nil)
        let a = try s.save(record("Open Mail"), name: "Mail")
        #expect(throws: RoutineError.duplicateName) { try s.save(record("Open Mail app"), name: " MAIL ") }
        #expect(throws: RoutineError.emptyName) { try s.save(record("Open Notes"), name: " \n ") }
        let long = try s.save(record("Open Notes"), name: String(repeating: "n", count: 100))
        #expect(long.name.count == Routine.nameLimit)
        #expect(s.routines.map(\.id) == [a.id, long.id])
    }

    @Test func savingTheSameRecordAgainRenamesIt() throws {
        let s = RoutineStore(directory: nil)
        let r = record("Sort desktop screenshots")
        let first = try s.save(r, name: "Sort")
        let second = try s.save(r, name: "Tidy desktop")
        #expect(second.id == first.id)
        #expect(s.routines.map(\.name) == ["Tidy desktop"])
    }

    @Test func renameAndRemoveAreSaved() throws {
        let tmp = TempFolder()
        defer { tmp.cleanUp() }
        let directory = DataDirectory(url: tmp.sub("data"))
        let s = RoutineStore(directory: directory)
        let a = try s.save(record("Open Mail"), name: "Mail")
        let b = try s.save(record("Open Notes"), name: "Notes")
        try s.rename(a.id, to: "Inbox")
        #expect(throws: RoutineError.duplicateName) { try s.rename(b.id, to: "inbox") }
        #expect(throws: RoutineError.notFound) { try s.rename(UUID(), to: "x") }
        let reread = RoutineStore(directory: directory)
        reread.load()
        #expect(reread.routines.map(\.name) == ["Inbox", "Notes"])

        try s.remove(a.id)
        try s.remove(b.id)
        #expect(s.routines.isEmpty)
        #expect(try directory.fileNames().isEmpty)
    }

    @Test func aRequestWithAHiddenPartIsNotSaved() {
        let s = RoutineStore(directory: nil)
        #expect(throws: RoutineError.redacted) { try s.save(record("Log in with password •••", redacted: true), name: "Login") }
        #expect(s.routines.isEmpty)
    }
}
