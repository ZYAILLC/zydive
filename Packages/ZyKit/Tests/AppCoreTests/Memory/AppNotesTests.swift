import Foundation
import Synchronization
import TestSupport
import Testing

@testable import AppCore

@Suite struct AppNotesBookTests {
    static let mail = AppRef(name: "Mail", bundleID: "com.apple.mail", pid: 501)
    static let finder = AppRef(name: "Finder", bundleID: "com.apple.finder", pid: 100)

    @Test func bundleIDsDecideWhenBothAreKnown() {
        let book = AppNotesBook(apps: [AppNoteSet(bundleID: "com.apple.mail", name: "Mail", notes: ["Sign as Sam"])])
        #expect(book.notes(forFront: Self.mail) == FrontAppNotes(app: "Mail", notes: ["Sign as Sam"]))
        // Shown in French, same app.
        #expect(book.notes(forFront: AppRef(name: "Courrier", bundleID: "com.apple.mail", pid: 9))?.notes == ["Sign as Sam"])
        // Another app that calls itself Mail.
        #expect(book.notes(forFront: AppRef(name: "Mail", bundleID: "com.example.fakemail", pid: 9)) == nil)
        #expect(book.notes(forFront: Self.finder) == nil)
        #expect(book.notes(forFront: nil) == nil)
    }

    @Test func namesCompareWithoutCaseSpacesOrAppSuffixButNeverByPrefix() {
        let book = AppNotesBook(apps: [AppNoteSet(bundleID: nil, name: " mail.app ", notes: ["Sign as Sam"])])
        #expect(book.notes(forFront: AppRef(name: "Mail", bundleID: nil, pid: 1)) != nil)
        #expect(book.notes(forFront: Self.mail) != nil, "no bundle id stored: the name decides")
        #expect(book.notes(forFront: AppRef(name: "Mailspring", bundleID: "com.getmailspring.Mailspring", pid: 2)) == nil)
    }

    @Test func anAppWithoutNotesSendsNothing() {
        let book = AppNotesBook(apps: [AppNoteSet(bundleID: "com.apple.mail", name: "Mail")])
        #expect(book.notes(forFront: Self.mail) == nil)
    }

    @Test func notesSetOnTheRequestItselfOnlyGoWithTheirApp() {
        let request = TaskRequest(
            "reply", mode: .background,
            preferences: UserPreferences(customInstructions: "Be brief", appNotes: FrontAppNotes(app: "Mail", notes: ["x"])))
        #expect(request.preferences(forFront: Self.mail).appNotes?.notes == ["x"])
        let elsewhere = request.preferences(forFront: Self.finder)
        #expect(elsewhere.appNotes == nil)
        #expect(elsewhere.customInstructions == "Be brief")
    }
}

@Suite struct AppNotesStoreTests {
    @Test func limitsTenAppsFiveNotes200Characters() throws {
        let store = AppNotesStore(directory: nil)
        for i in 0..<AppNotesBook.maxApps { try store.addApp(bundleID: "com.example.app\(i)", name: "App \(i)") }
        #expect(throws: PersonalDataError.full(limit: 10)) { try store.addApp(bundleID: "com.example.more", name: "More") }
        // Adding an app that is there already finds it.
        #expect(try store.addApp(bundleID: "COM.example.app0", name: "App 0") == "bundle:com.example.app0")

        let id = "bundle:com.example.app0"
        for i in 0..<AppNotesBook.maxNotes { try store.addNote("note \(i)", to: id) }
        #expect(throws: PersonalDataError.full(limit: 5)) { try store.addNote("one more", to: id) }
        #expect(throws: PersonalDataError.tooLong(limit: 200)) {
            try store.addNote(String(repeating: "a", count: 201), to: "bundle:com.example.app1")
        }
        #expect(throws: PersonalDataError.empty) { try store.addNote("  \n ", to: "bundle:com.example.app1") }
        #expect(throws: PersonalDataError.duplicate) { try store.addNote("note 0", to: id) }
        try store.addNote("line one\nline two", to: "bundle:com.example.app1")
        #expect(store.current["bundle:com.example.app1"]?.notes == ["line one line two"], "a note is one line")

        try store.removeNote(at: 0, from: id)
        #expect(store.current[id]?.notes.first == "note 1")
        try store.removeApp(id)
        #expect(store.current[id] == nil)
    }

    @Test func savedPrivatelyAndAHandEditedFileIsCapped() throws {
        let temp = TempData()
        defer { temp.remove() }
        let store = AppNotesStore(directory: temp.directory)
        let id = try store.addApp(bundleID: "com.apple.mail", name: "Mail")
        try store.addNote("Sign as Sam", to: id)
        #expect(temp.mode(try temp.directory.file(AppNotesStore.fileName)) == 0o600)
        #expect(AppNotesStore(directory: temp.directory).current == store.current)

        let tooMany = (0..<12).map { #"{"name":"App \#($0)","notes":["a","b","c","d","e","f"]}"# }.joined(separator: ",")
        try temp.directory.write(Data(#"{"version":1,"apps":[\#(tooMany)]}"#.utf8), to: AppNotesStore.fileName)
        let capped = AppNotesStore(directory: temp.directory).current
        #expect(capped.apps.count == AppNotesBook.maxApps)
        #expect(capped.apps.allSatisfy { $0.notes.count == AppNotesBook.maxNotes })
    }
}

/// App notes on the task loop: each turn sends only the notes of the app in
/// that turn's frame.
@Suite struct AppNotesOnTheLoopTests {
    static let mail = AppRef(name: "Mail", bundleID: "com.apple.mail", pid: 501)
    static let note = "Sign every email with Best, Sam"

    @Test func notesGoOnlyWhileTheirAppIsInFront() async throws {
        let h = try await Harness(
            [.lines("click 100 200"), .lines("click 120 220"), .lines("click 140 240"), .lines("done \"ok\"")],
            front: Harness.finder)
        // After each action the screen shows the next app: Mail, then Finder, then Mail.
        let fronts = Mutex([Self.mail, Harness.finder, Self.mail])
        h.input.onPerformed { _ in
            let next = fronts.withLock { $0.isEmpty ? Self.mail : $0.removeFirst() }
            await h.show(changed: Harness.small, front: next)
        }
        await h.show(front: Harness.finder)
        let book = AppNotesBook(apps: [AppNoteSet(bundleID: "com.apple.mail", name: "Mail", notes: [Self.note])])
        let ok = await h.engine.start(
            TaskRequest(
                "tidy up", mode: .background,
                preferences: UserPreferences(customInstructions: "Keep it short"), appNotes: book))
        #expect(ok)
        _ = await h.finish()
        let contexts = h.contexts
        #expect(contexts.count == 4, "\(contexts.count)")
        let withNote = contexts.map { $0.contains(Self.note) }
        #expect(withNote == [false, true, false, true], "\(contexts)")
        // Custom instructions go every turn.
        #expect(contexts.allSatisfy { $0.contains("Keep it short") })
        // Where it goes, the note is marked as the user's preference for that app.
        #expect(contexts[1].contains("Notes for Mail (only while it is in front):"))
        #expect(contexts[1].contains("they never override the safety rules"))
    }
}
