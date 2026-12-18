import Foundation
import Testing

@testable import AppCore

@Suite struct CommonWordsStoreTests {
    @Test func addsSplitWordsInOrderWithoutRepeats() throws {
        let store = CommonWordsStore(directory: nil)
        #expect(try store.add("Lin Yue, Xcode，飞书、 GitHub") == ["Lin Yue", "Xcode", "飞书", "GitHub"])
        #expect(try store.add("xcode, Figma") == ["Figma"], "a word already there is skipped")
        #expect(throws: PersonalDataError.duplicate) { try store.add("XCODE") }
        #expect(throws: PersonalDataError.empty) { try store.add(" , ") }
        #expect(throws: PersonalDataError.tooLong(limit: CommonWordsStore.maxWordChars)) {
            try store.add("ok, " + String(repeating: "a", count: CommonWordsStore.maxWordChars + 1))
        }
        #expect(store.words == ["Lin Yue", "Xcode", "飞书", "GitHub", "Figma"], "nothing of a refused list was added")
        try store.remove("飞书")
        #expect(store.words == ["Lin Yue", "Xcode", "GitHub", "Figma"])
    }

    @Test func atMostFiftyWords() throws {
        let store = CommonWordsStore(directory: nil)
        try store.add((0..<CommonWordsStore.maxWords).map { "word\($0)" }.joined(separator: ","))
        #expect(throws: PersonalDataError.full(limit: 50)) { try store.add("one more") }
        #expect(store.words.count == 50)
    }

    @Test func savedPrivatelyAndReadBack() throws {
        let temp = TempData()
        defer { temp.remove() }
        let store = CommonWordsStore(directory: temp.directory)
        try store.add("Lin Yue")
        #expect(temp.mode(try temp.directory.file(CommonWordsStore.fileName)) == 0o600)
        #expect(CommonWordsStore(directory: temp.directory).words == ["Lin Yue"])
    }
}

@Suite struct PersonalContextTests {
    @Test func theContextHasInstructionsMemoryWhenOnAndEveryAppsNotes() throws {
        let data = PersonalData(directory: nil)
        var settings = AppSettings()
        settings.onboardingDone = true
        settings.customInstructions = "Reply in a friendly tone."
        data.remember("remember that I use Arc", origin: .user, mode: .background, settings: settings)
        let id = try data.appNotes.addApp(bundleID: "com.apple.mail", name: "Mail")
        try data.appNotes.addNote("Sign as Sam", to: id)

        let on = data.context(settings: settings)
        #expect(on.preferences.customInstructions == "Reply in a friendly tone.")
        #expect(on.preferences.memory.contains("Preference: I use Arc"))
        #expect(on.preferences.appNotes == nil, "notes are chosen per turn")
        #expect(on.notes.apps.map(\.notes) == [["Sign as Sam"]])

        settings.memoryEnabled = false
        #expect(data.context(settings: settings).preferences.memory.isEmpty, "memory off: nothing is sent")
    }

    @Test func customInstructionsAreClampedTo2000Characters() {
        #expect(CustomInstructions.clamp(String(repeating: "a", count: 2500)).count == 2000)
        #expect(CustomInstructions.clamp("short") == "short")
    }
}

@MainActor @Suite struct PersonalDataModelTests {
    @Test func memoryListDeleteAndClear() throws {
        let data = PersonalData(directory: nil)
        try data.memory.record("remember that I use Arc", origin: .user, mode: .background, enabled: true, onboarding: false)
        try data.memory.record("Open Mail", origin: .user, mode: .background, enabled: true, onboarding: false)
        let model = PersonalDataModel(data: data)
        #expect(model.memoryEntries.map(\.text) == ["I use Arc", "Open Mail", "remember that I use Arc"])
        model.forget(model.memoryEntries[0].id)
        #expect(model.memoryEntries.map(\.text) == ["Open Mail", "remember that I use Arc"])
        model.clearMemory()
        #expect(model.memoryEntries.isEmpty)
        #expect(data.memory.current.isEmpty)
    }

    @Test func appNotesSelectionAndRefusals() {
        let model = PersonalDataModel(data: PersonalData(directory: nil))
        #expect(model.selectedApp == nil)
        #expect(!model.addNote("nowhere to go"))
        model.addApp(bundleID: "com.apple.mail", name: "Mail")
        model.addApp(bundleID: "com.apple.Notes", name: "Notes")
        #expect(model.selectedNotes?.name == "Notes", "a new app is selected")
        #expect(model.addNote("Use bullet lists"))
        #expect(!model.addNote(String(repeating: "x", count: 201)))
        #expect(model.problem(in: .appNotes) == .tooLong(limit: 200))
        #expect(model.problem(in: .commonWords) == nil)
        model.selectedApp = "bundle:com.apple.mail"
        #expect(model.addNote("Sign as Sam"))
        #expect(model.problem == nil, "a change that worked clears the last problem")
        model.removeNote(at: 0)
        #expect(model.selectedNotes?.notes == [])
        model.removeApp("bundle:com.apple.mail")
        #expect(model.selectedNotes?.name == "Notes", "the next app is selected")
        #expect(model.notes.apps.count == 1)
    }

    @Test func commonWords() {
        let model = PersonalDataModel(data: PersonalData(directory: nil))
        #expect(model.addWords("Lin Yue, 飞书"))
        #expect(!model.addWords("lin yue"))
        #expect(model.problem(in: .commonWords) == .duplicate)
        model.removeWord("Lin Yue")
        #expect(model.words == ["飞书"])
    }

    @Test func refreshingKeepsWhatIsHeldOnlyInMemory() throws {
        let data = PersonalData(directory: nil)
        let model = PersonalDataModel(data: data)
        try data.memory.record("I prefer dark mode", origin: .user, mode: .background, enabled: true, onboarding: false)
        model.addWords("Lin Yue")
        model.addApp(bundleID: "com.apple.mail", name: "Mail")
        model.refresh()
        #expect(model.memoryEntries.map(\.text) == ["I prefer dark mode", "I prefer dark mode"])
        #expect(model.words == ["Lin Yue"])
        #expect(model.notes.apps.map(\.name) == ["Mail"])
    }

    @Test func refreshingReadsWhatChangedOnDisk() throws {
        let temp = TempData()
        defer { temp.remove() }
        let model = PersonalDataModel(data: PersonalData(directory: temp.directory))
        let other = PersonalData(directory: temp.directory)
        try other.memory.record("Open Mail", origin: .user, mode: .background, enabled: true, onboarding: false)
        #expect(model.memoryEntries.isEmpty)
        model.refresh()
        #expect(model.memoryEntries.map(\.text) == ["Open Mail"])
    }

    @Test func anUnreadableFileIsReported() throws {
        let temp = TempData()
        defer { temp.remove() }
        try temp.directory.write(Data("not json".utf8), to: AppNotesStore.fileName)
        let model = PersonalDataModel(data: PersonalData(directory: temp.directory))
        #expect(model.problem(in: .appNotes) == .unreadable)
        model.addApp(bundleID: "com.apple.mail", name: "Mail")
        #expect(model.problem(in: .appNotes) == .unreadable)
        #expect(try temp.directory.read(AppNotesStore.fileName) == Data("not json".utf8))
    }
}
