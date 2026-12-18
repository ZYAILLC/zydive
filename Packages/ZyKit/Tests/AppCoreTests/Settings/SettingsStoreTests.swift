import Foundation
import Synchronization
import Testing

@testable import AppCore

/// Settings are one versioned JSON value: older data (fewer fields, the
/// pre-versioned language key, an older version) reads, newer data (unknown
/// fields, a newer version) survives being written back by this build, and
/// a bad field falls back on its own.
@Suite struct SettingsStoreTests {
    private func stored(_ json: String) -> MemorySettingsBackend {
        MemorySettingsBackend([SettingsCodec.defaultsKey: Data(json.utf8)])
    }

    private func root(_ backend: MemorySettingsBackend) throws -> [String: JSONValue] {
        let data = try #require(backend.data(forKey: SettingsCodec.defaultsKey))
        return try #require(try JSONDecoder().decode(JSONValue.self, from: data).objectValue)
    }

    private func savedSettings(_ backend: MemorySettingsBackend) throws -> [String: JSONValue] {
        try #require(try root(backend)["settings"]?.objectValue)
    }

    @Test func nothingStoredGivesTheDefaults() {
        let store = SettingsStore(backend: MemorySettingsBackend())
        let s = store.current
        #expect(store.loadReport.source == .defaults)
        #expect(s.language == .english)
        #expect(s.askMeFirst)
        #expect(!s.otherAIToolsEnabled)
        #expect(!s.allowTakeover)
        #expect(s.historyRetention == .days30)
        #expect(s.confirmWaitSeconds == 30)
        #expect(s.neverLookApps == nil)
        #expect(s == AppSettings())
    }

    @Test func thePreVersionedLanguageKeyIsRead() throws {
        let backend = MemorySettingsBackend()
        backend.setString("zh-Hans", forKey: SettingsCodec.legacyLanguageKey)
        let store = SettingsStore(backend: backend)
        #expect(store.loadReport.source == .legacy)
        #expect(store.loadReport.storedVersion == 0)
        #expect(store.current.language == .simplifiedChinese)
        // Nothing is written until something changes.
        #expect(backend.data(forKey: SettingsCodec.defaultsKey) == nil)

        store.update { $0.appearance = .dark }
        let again = SettingsStore(backend: backend)
        #expect(again.loadReport.source == .stored)
        #expect(again.current.language == .simplifiedChinese)
        #expect(again.current.appearance == .dark)
    }

    @Test func theVersionedValueWinsOverTheLegacyKey() {
        let backend = stored(#"{"version":1,"settings":{"language":"en"}}"#)
        backend.setString("zh-Hans", forKey: SettingsCodec.legacyLanguageKey)
        #expect(SettingsStore(backend: backend).current.language == .english)
    }

    @Test func anUnknownLegacyLanguageFallsBackToEnglish() {
        let backend = MemorySettingsBackend()
        backend.setString("fr", forKey: SettingsCodec.legacyLanguageKey)
        #expect(SettingsStore(backend: backend).current.language == .english)
    }

    /// Settings saved by an earlier build that had fewer fields.
    @Test func olderSettingsWithFewerFieldsRead() {
        let store = SettingsStore(
            backend: stored(
                #"{"version":1,"settings":{"language":"zh-Hans","askMeFirst":false,"historyRetention":"7d","voice":{"sounds":false}}}"#
            ))
        let s = store.current
        #expect(store.loadReport == .init(source: .stored, storedVersion: 1, preservedCount: 0))
        #expect(s.language == .simplifiedChinese)
        #expect(!s.askMeFirst)
        #expect(s.historyRetention == .days7)
        #expect(!s.voice.sounds)
        // Fields the old build did not have keep their defaults.
        #expect(s.voice.recognizer == .system)
        #expect(s.defaultMode == .background)
        #expect(s.shortcuts == ShortcutSettings())
        #expect(s.preserved.isEmpty)
    }

    @Test func aFieldThatDoesNotReadFallsBackAloneAndIsKeptRaw() throws {
        let long = String(repeating: "x", count: AppSettings.customInstructionsLimit + 1)
        let backend = stored(
            #"{"version":1,"settings":{"language":"klingon","askMeFirst":"yes","confirmWaitSeconds":45,"memoryEnabled":false,"customInstructions":"\#(long)"}}"#
        )
        let store = SettingsStore(backend: backend)
        let s = store.current
        #expect(s.language == .english)
        #expect(s.askMeFirst)
        #expect(s.confirmWaitSeconds == 30)
        #expect(s.customInstructions == "")
        #expect(!s.memoryEnabled, "a good field next to bad ones still reads")
        #expect(Set(s.preserved.keys) == ["language", "askMeFirst", "confirmWaitSeconds", "customInstructions"])
        #expect(store.loadReport.preservedCount == 4)

        // Changing another setting writes the raw values back unchanged.
        store.update { $0.appearance = .light }
        var saved = try savedSettings(backend)
        #expect(saved["language"] == .string("klingon"))
        #expect(saved["askMeFirst"] == .string("yes"))
        #expect(saved["confirmWaitSeconds"] == .number(45))
        #expect(saved["appearance"] == .string("light"))

        // Once the user picks a value, theirs wins.
        store.update { $0.language = .simplifiedChinese }
        saved = try savedSettings(backend)
        #expect(saved["language"] == .string("zh-Hans"))
        #expect(store.current.preserved["language"] == nil)
        #expect(saved["askMeFirst"] == .string("yes"))
    }

    /// Settings written by a newer build: this build keeps what it does not
    /// know, and the version number, when it saves.
    @Test func newerSettingsKeepTheirUnknownFieldsAndVersion() throws {
        let backend = stored(
            #"{"version":3,"settings":{"language":"zh-Hans","futureFeature":{"level":2,"names":["a","b"]},"defaultMode":"teleport"}}"#
        )
        let store = SettingsStore(backend: backend)
        #expect(store.loadReport.storedVersion == 3)
        #expect(store.current.language == .simplifiedChinese)
        #expect(store.current.defaultMode == .background)

        store.update { $0.memoryEnabled = false }
        let r = try root(backend)
        #expect(r["version"] == .number(3))
        let saved = try savedSettings(backend)
        #expect(
            saved["futureFeature"]
                == .object(["level": .number(2), "names": .array([.string("a"), .string("b")])]))
        #expect(saved["defaultMode"] == .string("teleport"))
        #expect(saved["memoryEnabled"] == .bool(false))
        #expect(saved["language"] == .string("zh-Hans"))
    }

    @Test func aValueThatIsNotSettingsIsBackedUpOnceAndReplaced() throws {
        let garbage = Data("not json at all".utf8)
        let backend = MemorySettingsBackend([SettingsCodec.defaultsKey: garbage])
        backend.setString("zh-Hans", forKey: SettingsCodec.legacyLanguageKey)
        let store = SettingsStore(backend: backend)
        #expect(store.loadReport.source == .unreadable)
        #expect(store.current.language == .simplifiedChinese)
        #expect(backend.data(forKey: SettingsCodec.unreadableBackupKey) == garbage)

        store.update { $0.onboardingDone = true }
        #expect(SettingsStore(backend: backend).current.onboardingDone)

        // A second unreadable value does not replace the first backup.
        backend.set(Data(#"{"version":"one"}"#.utf8), forKey: SettingsCodec.defaultsKey)
        _ = SettingsStore(backend: backend)
        #expect(backend.data(forKey: SettingsCodec.unreadableBackupKey) == garbage)
    }

    @Test func upgradeStepsRunInOrderFromTheStoredVersion() {
        let codec = SettingsCodec(
            currentVersion: 3,
            migrations: [
                1: { object in
                    // Version 2 renamed "uiLanguage" to "language".
                    if let v = object.removeValue(forKey: "uiLanguage") { object["language"] = v }
                },
                2: { object in
                    // Version 3 turned "takeover" ("on"/"off") into a flag.
                    if case .string(let s)? = object.removeValue(forKey: "takeover") {
                        object["allowTakeover"] = .bool(s == "on")
                    }
                },
            ])
        let v1 = SettingsStore(
            backend: stored(#"{"version":1,"settings":{"uiLanguage":"zh-Hans","takeover":"on"}}"#), codec: codec)
        #expect(v1.current.language == .simplifiedChinese)
        #expect(v1.current.allowTakeover)
        #expect(v1.current.preserved.isEmpty)

        // Version 2 data skips the first step.
        let v2 = SettingsStore(
            backend: stored(#"{"version":2,"settings":{"uiLanguage":"zh-Hans","takeover":"on"}}"#), codec: codec)
        #expect(v2.current.language == .english)
        #expect(v2.current.allowTakeover)
        #expect(v2.current.preserved["uiLanguage"] == .string("zh-Hans"))
    }

    @Test func everyFieldSurvivesARoundTrip() {
        let backend = MemorySettingsBackend()
        let store = SettingsStore(backend: backend)
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        store.update { s in
            s.language = .simplifiedChinese
            s.appearance = .dark
            s.showMenuBarIcon = false
            s.customInstructions = "Answer briefly."
            s.memoryEnabled = false
            s.historyRetention = .off
            s.taskModel = ModelChoice(vendor: "openai", model: "gpt-5")
            s.judgeModel = ModelChoice(vendor: "local", model: "small", endpoint: "http://127.0.0.1:8000/v1")
            s.liveModel = nil
            s.consents = [ConsentRecord(vendor: "openai", address: "https://api.openai.com/v1", noticeVersion: 2, agreedAt: when)]
            s.voice.spokenLanguage = "zh-CN"
            s.voice.readAnswersAloud = true
            s.voice.microphoneUID = "BuiltInMicrophoneDevice"
            s.defaultMode = .guide
            s.allowTakeover = true
            s.takeoverSensitivity = .high
            s.askMeFirst = false
            s.confirmWaitSeconds = 60
            s.shareScope = .app(bundleID: "com.apple.Safari")
            s.neverLookApps = []
            s.otherAIToolsEnabled = true
            s.shortcuts = ShortcutSettings(talk: Shortcut.defaultTalk, openBox: nil, stop: nil, live: nil)
            s.checkUpdatesAutomatically = true
            s.onboardingDone = true
        }
        let again = SettingsStore(backend: backend)
        #expect(again.current == store.current)
        #expect(again.current.neverLookApps == [], "an emptied list stays empty, not the default")
        #expect(again.current.shortcuts.openBox == nil, "a removed shortcut stays removed")
        #expect(again.current.consents.first?.agreedAt == when)
    }

    @Test func valuesSetInCodeAreBroughtIntoRange() {
        let store = SettingsStore(backend: MemorySettingsBackend())
        store.update {
            $0.confirmWaitSeconds = 50
            $0.customInstructions = String(repeating: "字", count: 3000)
        }
        #expect(store.current.confirmWaitSeconds == 60)
        #expect(store.current.customInstructions.count == AppSettings.customInstructionsLimit)
    }

    @Test func listenersHearEachChangeButNotANoOp() async {
        let store = SettingsStore(backend: MemorySettingsBackend())
        var updates = store.changes().makeAsyncIterator()
        #expect(await updates.next()?.appearance == .system)
        store.update { $0.appearance = .system }  // no change
        store.update { $0.appearance = .dark }
        #expect(await updates.next()?.appearance == .dark)
    }

    @Test func aNoOpUpdateWritesNothing() {
        let backend = MemorySettingsBackend()
        SettingsStore(backend: backend).update { $0.language = .english }
        #expect(backend.data(forKey: SettingsCodec.defaultsKey) == nil)
    }

    @Test func eraseAllRemovesEveryKeyAndResets() {
        let backend = MemorySettingsBackend([SettingsCodec.unreadableBackupKey: Data("x".utf8)])
        backend.setString("zh-Hans", forKey: SettingsCodec.legacyLanguageKey)
        let store = SettingsStore(backend: backend)
        store.update { $0.memoryEnabled = false }
        store.eraseAll()
        #expect(backend.keys.isEmpty)
        #expect(store.current == AppSettings())
        #expect(SettingsStore(backend: backend).loadReport.source == .defaults)
    }

    @Test func theUserDefaultsBackendRoundTrips() throws {
        let suite = "zk-settings-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("zh-Hans", forKey: SettingsCodec.legacyLanguageKey)
        let store = SettingsStore(backend: UserDefaultsSettingsBackend(defaults))
        #expect(store.current.language == .simplifiedChinese)
        store.update { $0.historyRetention = .forever }
        let again = SettingsStore(backend: UserDefaultsSettingsBackend(defaults))
        #expect(again.current.historyRetention == .forever)
        #expect(again.current.language == .simplifiedChinese)
    }

    @Test func concurrentUpdatesAreNotLost() async {
        let store = SettingsStore(backend: MemorySettingsBackend())
        let n = Mutex(0)
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<100 {
                group.addTask {
                    store.update { $0.consents.append(ConsentRecord(vendor: "v\(i)", address: "a", noticeVersion: 1, agreedAt: Date(timeIntervalSince1970: 0))) }
                    n.withLock { $0 += 1 }
                }
            }
        }
        #expect(n.withLock { $0 } == 100)
        #expect(Set(store.current.consents.map(\.vendor)).count == 100)
    }
}
