import Foundation
import Testing

@testable import AppCore

/// A private data folder of its own under the temporary folder.
struct TempData {
    let root: URL
    let directory: DataDirectory

    init() {
        root = FileManager.default.temporaryDirectory.appending(path: "memory-tests-\(UUID().uuidString)")
        directory = DataDirectory(url: root.appending(path: "data"))
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: directory.url.appending(path: name).path(percentEncoded: false))
    }

    func mode(_ url: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.posixPermissions] as? NSNumber)?
            .intValue
    }
}

@Suite struct MemoryPolicyTests {
    static let others: [RequestOrigin] = [.externalTool(name: "Claude Desktop"), .agy, .liveModel, .routine]

    @Test func tasksFromOtherToolsAgyTheRealtimeModelAndRoutinesAreNeverRemembered() throws {
        let temp = TempData()
        defer { temp.remove() }
        let store = MemoryStore(directory: temp.directory)
        for origin in Self.others {
            for mode in [RunMode.background, .takeover, .guide] {
                let kept = try store.record(
                    "Remember that I always use Arc", origin: origin, mode: mode, enabled: true, onboarding: false)
                #expect(!kept, "\(origin) \(mode)")
            }
        }
        #expect(store.current.isEmpty)
        #expect(!temp.exists(MemoryStore.fileName), "nothing was written")
    }

    @Test func dryRunsOnboardingAndMemoryOffAreNeverRemembered() throws {
        let store = MemoryStore(directory: nil)
        #expect(try !store.record("I prefer dark mode", origin: .user, mode: .dryRun, enabled: true, onboarding: false))
        #expect(try !store.record("I prefer dark mode", origin: .user, mode: .background, enabled: true, onboarding: true))
        #expect(try !store.record("I prefer dark mode", origin: .user, mode: .background, enabled: false, onboarding: false))
        #expect(store.current.isEmpty)
        #expect(try store.record("I prefer dark mode", origin: .user, mode: .background, enabled: true, onboarding: false))
        #expect(store.current.preferences.map(\.text) == ["I prefer dark mode"])
    }

    @Test func personalDataRemembersOnlyAfterOnboardingAndWithMemoryOn() {
        let data = PersonalData(directory: nil)
        var settings = AppSettings()
        settings.onboardingDone = false
        #expect(!data.remember("Open Mail", origin: .user, mode: .background, settings: settings))
        settings.onboardingDone = true
        settings.memoryEnabled = false
        #expect(!data.remember("Open Mail", origin: .user, mode: .background, settings: settings))
        settings.memoryEnabled = true
        #expect(!data.remember("Open Mail", origin: .agy, mode: .background, settings: settings))
        #expect(!data.remember("Open Mail", origin: .externalTool(name: "x"), mode: .background, settings: settings))
        #expect(data.memory.current.isEmpty)
        #expect(data.remember("Open Mail", origin: .user, mode: .background, settings: settings))
        #expect(data.memory.current.requests.map(\.text) == ["Open Mail"])
    }
}

@Suite struct MemoryTextTests {
    @Test(arguments: [
        ("remember that I use Arc", "I use Arc"),
        ("Remember: my manager is Lin Yue", "my manager is Lin Yue"),
        ("I prefer dark mode", "I prefer dark mode"),
        ("call me Sam", "call me Sam"),
        ("Open Mail, always reply in French", "always reply in French"),
        ("记住我用 Arc 浏览器", "我用 Arc 浏览器"),
        ("请记住：周报发给林悦", "周报发给林悦"),
        ("我喜欢深色模式", "我喜欢深色模式"),
        ("我习惯用 Chrome 打开网页", "我习惯用 Chrome 打开网页"),
        ("打开邮件，以后都用 Outlook 发", "以后都用 Outlook 发"),
        ("总是用中文回复", "总是用中文回复"),
        ("不要再打开声音", "不要再打开声音"),
        ("叫我小王", "叫我小王"),
        ("我叫林悦", "我叫林悦"),
    ])
    func statedPreferences(_ request: String, _ preference: String) {
        #expect(MemoryText.statedPreference(in: request) == preference)
    }

    @Test(arguments: ["Open Mail", "打开邮件", "Remember", "记住", "scroll down", "Open Mail.app now"])
    func requestsWithoutAPreference(_ request: String) {
        #expect(MemoryText.statedPreference(in: request) == nil)
    }

    @Test(arguments: [
        "remember my password is hunter2",
        "My PIN code is 4821",
        "use the API key for the test account",
        "remember the token for the bot",
        "the verification code is 552211",
        "记住我的密码是 abc123",
        "验证码是 552211",
        "记住口令",
        "记住我的key是sk-proj4f9a8b7c6d5e",
        "save ghp_a1b2c3d4e5f6g7h8i9j0 in a note",
        "type 4111 1111 1111 1111 into the form",
        "remember x7Kq9Lm2Pz8Rt4Vw6Yb1Nc3",
    ])
    func secretsAreDroppedWhole(_ request: String) throws {
        #expect(MemoryText.clean(request) == nil)
        let store = MemoryStore(directory: nil)
        #expect(try !store.record(request, origin: .user, mode: .background, enabled: true, onboarding: false))
        #expect(store.current.isEmpty)
    }

    @Test func entriesAreOneLineAndCapped() {
        let long = String(repeating: "word ", count: 100)
        let cleaned = MemoryText.clean("first line\nsecond\tline")
        #expect(cleaned == "first line second line")
        #expect(MemoryText.clean(long)!.unicodeScalars.count <= MemoryStore.maxEntryChars)
        #expect(MemoryText.clean("   \n ") == nil)
    }
}

@Suite struct MemoryStoreTests {
    func record(_ store: MemoryStore, _ text: String, at t: Double = 0) throws {
        try store.record(
            text, origin: .user, mode: .background, enabled: true, onboarding: false,
            at: Date(timeIntervalSince1970: t))
    }

    @Test func keepsTheLatestTwelveOfEachNewestFirstWithoutRepeats() throws {
        let store = MemoryStore(directory: nil)
        for i in 0..<15 { try record(store, "I prefer setting \(i)", at: Double(i)) }
        try record(store, "i prefer SETTING 14", at: 99)
        let c = store.current
        #expect(c.requests.count == MemoryStore.maxRequests)
        #expect(c.preferences.count == MemoryStore.maxPreferences)
        #expect(c.preferences.first?.text == "i prefer SETTING 14", "the repeat moves to the front once")
        #expect(c.preferences.filter { $0.text.lowercased() == "i prefer setting 14" }.count == 1)
        #expect(!c.preferences.contains { $0.text == "I prefer setting 2" }, "the oldest fell out")
    }

    @Test func contextIsAtMost1500CharactersAndKeepsPreferencesFirst() throws {
        let store = MemoryStore(directory: nil)
        let filler = String(repeating: "x", count: 150)
        for i in 0..<12 { try record(store, "open report \(i) \(filler)", at: Double(i)) }
        for i in 0..<12 { try record(store, "I prefer layout \(i) \(filler)", at: Double(100 + i)) }
        let lines = store.contextLines()
        let size = lines.reduce(0) { $0 + $1.unicodeScalars.count + 1 }
        #expect(size <= MemoryStore.maxContextChars)
        #expect(lines.allSatisfy { $0.unicodeScalars.count <= ContextBuilder.Limits.memoryChars })
        // The newest preference is last (the context keeps the latest lines).
        #expect(lines.last?.hasPrefix("Preference: I prefer layout 11") == true)
        #expect(lines.contains { $0.hasPrefix("Preference: I prefer layout 4") })
        // Requests that did not fit were left out, not cut.
        let rendered = ContextBuilder.preferences(UserPreferences(memory: lines))
        #expect(rendered.filter { $0.hasPrefix("- ") }.count == lines.count)
    }

    @Test func deletingOneAndClearingAll() throws {
        let store = MemoryStore(directory: nil)
        try record(store, "remember that I use Arc")
        try record(store, "Open Mail")
        let pref = try #require(store.current.preferences.first)
        try store.remove(pref.id)
        #expect(store.current.preferences.isEmpty)
        #expect(store.current.requests.count == 2)
        try store.clear()
        #expect(store.current.isEmpty)
        #expect(store.contextLines().isEmpty)
    }

    @Test func savedPrivatelyAndReadBack() throws {
        let temp = TempData()
        defer { temp.remove() }
        let store = MemoryStore(directory: temp.directory)
        try record(store, "remember that I use Arc", at: 1000)
        let file = try temp.directory.file(MemoryStore.fileName)
        #expect(temp.mode(file) == 0o600)
        #expect(temp.mode(temp.directory.url) == 0o700)
        let again = MemoryStore(directory: temp.directory)
        #expect(again.current == store.current)
        #expect(again.current.preferences.map(\.text) == ["I use Arc"])
    }

    @Test func anUnreadableFileIsNeverOverwrittenExceptByClear() throws {
        let temp = TempData()
        defer { temp.remove() }
        try temp.directory.write(Data(#"{"version":7,"requests":[]}"#.utf8), to: MemoryStore.fileName)
        let store = MemoryStore(directory: temp.directory)
        #expect(store.isUnreadable)
        #expect(throws: PersonalDataError.unreadable) { try record(store, "Open Mail") }
        #expect(try temp.directory.read(MemoryStore.fileName) == Data(#"{"version":7,"requests":[]}"#.utf8))
        try store.clear()
        #expect(!store.isUnreadable)
        try record(store, "Open Mail")
        #expect(MemoryStore(directory: temp.directory).current.requests.map(\.text) == ["Open Mail"])
    }

    @Test func aHandEditedFileKeepsOnlyWhatTheRulesAllow() throws {
        let temp = TempData()
        defer { temp.remove() }
        let id = UUID()
        let json = """
            {"version":1,"requests":[
              {"id":"\(id.uuidString)","kind":"request","text":"Open Mail","at":10},
              {"id":"\(UUID().uuidString)","kind":"request","text":"my password is hunter2","at":11},
              {"id":"\(UUID().uuidString)","kind":"preference","text":"wrong list","at":12}
            ]}
            """
        try temp.directory.write(Data(json.utf8), to: MemoryStore.fileName)
        let store = MemoryStore(directory: temp.directory)
        #expect(store.current.requests.map(\.text) == ["Open Mail"])
        #expect(store.current.requests.first?.id == id)
    }
}
