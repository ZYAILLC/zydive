import AppCore
import Foundation
import LegacyCapture
import Synchronization
import Testing
import TestSupport

@testable import MacBridge

@Suite struct SpeechVocabularyTests {
    @Test func commonWordsComeFirstThenTitleRunningAndInstalledApps() {
        let inputs = VocabularyInputs(
            commonWords: ["GitHub", "issue"], windowTitle: "Pull requests · GitHub — Google Chrome",
            runningApps: ["Google Chrome", "Slack"], installedApps: ["Figma", "Slack", "Safari"])
        #expect(
            SpeechVocabulary.words(inputs) == [
                "GitHub", "issue", "Pull requests", "Google Chrome", "Chrome", "Slack", "Figma", "Safari",
            ])
    }

    @Test func atMostAHundredAndCommonWordsAreNeverCrowdedOut() {
        let common = (0..<60).map { "word\($0)" }
        let inputs = VocabularyInputs(
            commonWords: common, windowTitle: "Inbox — Gmail", runningApps: (0..<30).map { "Running\($0)" },
            installedApps: (0..<300).map { "Installed\($0)" })
        let words = SpeechVocabulary.words(inputs)
        #expect(words.count == ContextualStrings.limit)
        #expect(Array(words.prefix(60)) == common)
        #expect(words[60] == "Inbox")
        #expect(words[61] == "Gmail")
        #expect(words[62] == "Running0")
        #expect(words.last == "Installed7")
        // With more common words than the limit, only they are given.
        let many = (0..<150).map { "w\($0)" }
        #expect(SpeechVocabulary.words(VocabularyInputs(commonWords: many, runningApps: ["Slack"])) == Array(many.prefix(100)))
    }

    @Test func appNamesAsPeopleSayThem() {
        #expect(SpeechVocabulary.spokenForms("Google Chrome") == ["Google Chrome", "Chrome"])
        #expect(SpeechVocabulary.spokenForms("Microsoft Excel") == ["Microsoft Excel", "Excel"])
        #expect(SpeechVocabulary.spokenForms("Visual Studio Code") == ["Visual Studio Code"])
        #expect(SpeechVocabulary.spokenForms("Adobe Photoshop Lightroom Classic") == ["Photoshop Lightroom Classic"])
        #expect(SpeechVocabulary.spokenForms("Some Very Long App Name") == [])
        #expect(SpeechVocabulary.spokenForms("微信") == ["微信"])
        #expect(SpeechVocabulary.spokenForms("  ") == [])
    }

    @Test func windowTitleTerms() {
        #expect(SpeechVocabulary.titleTerms("Issues · zyai/zydive · GitHub — Google Chrome") == [
            "Issues", "GitHub", "Google Chrome",
        ])
        // A long piece gives only its name-like words.
        #expect(
            SpeechVocabulary.titleTerms("Fix the crash when opening PDF files in macOS Preview (#42) - Xcode")
                == ["PDF", "macOS", "Xcode"])
        // Addresses, e-mail addresses, paths and plain numbers stay out.
        #expect(
            SpeechVocabulary.titleTerms("alice@example.com | https://example.com/a | ~/Documents | 2026 | 收件箱")
                == ["收件箱"])
        #expect(SpeechVocabulary.titleTerms("") == [])
        let long = (0..<20).map { "Part\($0)X" }.joined(separator: " | ")
        #expect(SpeechVocabulary.titleTerms(long).count == SpeechVocabulary.maxTitleTerms)
    }

    @Test func nameLikeWords() {
        #expect(["GitHub", "iOS", "PR", "macOS", "Xcode16", "iPhone", "README"].allSatisfy(SpeechVocabulary.isNameLike))
        #expect(!["the", "Crash", "when", "42", "a", "ABCDEFGH", "中文"].contains(where: SpeechVocabulary.isNameLike))
    }
}

/// Facts set by the test; records which window titles were read.
final class FakeFacts: VocabularyFacts {
    struct State {
        var front: VisibleApp?
        var titles: [pid_t: String] = [:]
        var running: [VisibleApp] = []
        var installed: [InstalledApp] = []
        var titleReads: [pid_t] = []
    }

    let state: Mutex<State>

    init(_ state: State) { self.state = Mutex(state) }

    func frontApp() async -> VisibleApp? { state.withLock { $0.front } }
    func windowTitle(pid: pid_t) async -> String? {
        state.withLock { s in
            s.titleReads.append(pid)
            return s.titles[pid]
        }
    }
    func runningApps() async -> [VisibleApp] { state.withLock { $0.running } }
    func installedApps() async -> [InstalledApp] { state.withLock { $0.installed } }
}

@Suite struct SpeechVocabularySourceTests {
    static let chrome = VisibleApp(name: "Google Chrome", bundleID: "com.google.Chrome", pid: 101)
    static let slack = VisibleApp(name: "Slack", bundleID: "com.tinyspeck.slackmacgap", pid: 102)
    static let onePassword = VisibleApp(name: "1Password", bundleID: "com.1password.1password", pid: 103)
    static let finder = VisibleApp(name: "Finder", bundleID: "com.apple.finder", pid: 104)

    static func facts(front: VisibleApp?) -> FakeFacts {
        FakeFacts(
            FakeFacts.State(
                front: front,
                titles: [101: "Pull requests · GitHub", 103: "Bank login — 1Password"],
                running: [finder, slack, chrome, onePassword],
                installed: [
                    InstalledApp(name: "Safari", bundleID: "com.apple.Safari"),
                    InstalledApp(name: "Figma", bundleID: "com.figma.Desktop"),
                    InstalledApp(name: "1Password", bundleID: "com.1password.1password"),
                    InstalledApp(name: "Notes", bundleID: "com.apple.Notes"),
                    InstalledApp(name: "Notion", bundleID: "notion.id"),
                ]))
    }

    static let neverLook: @Sendable (String?, pid_t?) -> Bool = { bundleID, _ in
        bundleID == "com.1password.1password"
    }

    @Test func gathersFrontFirstAndAppleAppsLast() async {
        let facts = Self.facts(front: Self.chrome)
        let source = SpeechVocabularySource(facts: facts, commonWords: { ["GitHub"] }, isNeverLook: Self.neverLook)
        let inputs = await source.inputs()
        #expect(inputs.commonWords == ["GitHub"])
        #expect(inputs.windowTitle == "Pull requests · GitHub")
        #expect(inputs.runningApps == ["Google Chrome", "Finder", "Slack"])
        #expect(inputs.installedApps == ["Figma", "Notion", "Safari", "Notes"])
        #expect(await source.words().prefix(4) == ["GitHub", "Pull requests", "Google Chrome", "Chrome"])
    }

    @Test func aNeverLookAppInFrontGivesNoTitleAndNoName() async {
        let facts = Self.facts(front: Self.onePassword)
        let source = SpeechVocabularySource(facts: facts, isNeverLook: Self.neverLook)
        let inputs = await source.inputs()
        #expect(inputs.windowTitle == nil)
        // Its title was not even read.
        #expect(facts.state.withLock { $0.titleReads }.isEmpty)
        #expect(!inputs.runningApps.contains("1Password"))
        #expect(!inputs.installedApps.contains("1Password"))
        let words = await source.words()
        #expect(!words.contains { $0.contains("1Password") || $0.contains("Bank") })
    }

    @Test func aRunningNeverLookProcessIsLeftOutByPid() async {
        // The guard's registry knows a never-look process by pid only.
        let facts = Self.facts(front: Self.slack)
        let source = SpeechVocabularySource(facts: facts) { _, pid in pid == 102 }
        let inputs = await source.inputs()
        #expect(inputs.windowTitle == nil)
        #expect(inputs.runningApps == ["Finder", "Google Chrome", "1Password"])
    }

    @Test func theNeverLookGuardDecides() async {
        let registry = ExcludedProcesses()
        let guardian = NeverLookGuard(
            list: NeverLookList(bundleIDs: ["com.1password.1password"]), registry: registry, running: { [] },
            lookup: { _ in nil }, notifications: NotificationCenter())
        let source = SpeechVocabularySource(facts: Self.facts(front: Self.onePassword), neverLook: guardian)
        let inputs = await source.inputs()
        #expect(inputs.windowTitle == nil)
        #expect(!inputs.runningApps.contains("1Password"))
        #expect(!inputs.installedApps.contains("1Password"))
    }

    @Test func commonWordsAreReadOnEveryRecording() async {
        let words = Mutex(["one"])
        let source = SpeechVocabularySource(
            facts: Self.facts(front: nil), commonWords: { words.withLock { $0 } }, isNeverLook: { _, _ in false })
        #expect(await source.inputs().commonWords == ["one"])
        words.withLock { $0 = ["two"] }
        #expect(await source.inputs().commonWords == ["two"])
    }

    @Test func aFrontAppMissingFromTheRunningListStillComesFirst() async {
        let facts = Self.facts(front: VisibleApp(name: "Figma", bundleID: "com.figma.Desktop", pid: 200))
        let inputs = await SpeechVocabularySource(facts: facts, isNeverLook: Self.neverLook).inputs()
        #expect(inputs.runningApps.first == "Figma")
    }

    /// Push-to-talk asks for the words after the microphone opened; they
    /// reach the recognizer prepared and capped.
    @Test func pushToTalkTakesTheWords() async throws {
        let rig = PushToTalkTests.Rig(readyAtOnce: true)
        let source = SpeechVocabularySource(
            facts: Self.facts(front: Self.chrome), commonWords: { ["GitHub", " GitHub "] }, isNeverLook: Self.neverLook)
        #expect(await rig.ptt.keyDown(locale: Locale(identifier: "zh-CN")) { await source.words() })
        _ = try #require(await rig.recognizer.waitForSession())
        let words = try #require(rig.recognizer.contexts.first)
        #expect(words == SpeechVocabulary.words(await source.inputs()))
        #expect(words.first == "GitHub" && words.filter { $0 == "GitHub" }.count == 1)
        #expect(!words.contains("1Password"))
        await rig.ptt.cancel()
    }
}

@Suite struct InstalledAppScannerTests {
    /// Writes a fake app bundle (only its Info.plist).
    static func makeApp(_ dir: URL, _ file: String, _ info: [String: Any]) throws {
        let contents = dir.appending(path: "\(file).app/Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: contents.appending(path: "Info.plist"))
    }

    @Test func readsBundlesInTheFoldersAndOneLevelDown() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "zy-apps-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let other = root.appending(path: "other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Self.makeApp(root, "Google Chrome", ["CFBundleName": "Chrome", "CFBundleDisplayName": "Google Chrome",
                                                 "CFBundleIdentifier": "com.google.Chrome"])
        try Self.makeApp(root, "zoom.us", ["CFBundleName": "zoom.us", "CFBundleIdentifier": "us.zoom.xos"])
        try Self.makeApp(root, "Helper", ["CFBundleName": "Helper", "LSUIElement": true, "CFBundleIdentifier": "x.helper"])
        try Self.makeApp(root.appending(path: "Microsoft Office"), "Microsoft Word", [
            "CFBundleName": "Microsoft Word", "CFBundleIdentifier": "com.microsoft.Word",
        ])
        try Self.makeApp(root.appending(path: "Suite/Deeper"), "Too Deep", ["CFBundleIdentifier": "x.deep"])
        // The same app in a second folder is listed once.
        try Self.makeApp(other, "Chrome Copy", ["CFBundleName": "Chrome", "CFBundleIdentifier": "com.google.Chrome"])
        // A bundle without an Info.plist is skipped.
        try FileManager.default.createDirectory(at: root.appending(path: "Broken.app"), withIntermediateDirectories: true)

        let apps = InstalledAppScanner.scan([root, other, root.appending(path: "missing")])
        #expect(apps.map(\.name) == ["Google Chrome", "Microsoft Word", "zoom.us"])
        let chrome = try #require(apps.first)
        #expect(chrome.bundleID == "com.google.Chrome")
        #expect(chrome.otherNames.contains("Chrome"))
        // The catalog for "open X" can be built from the same list.
        #expect(AppCatalog(apps: apps).resolve("chrome", folderOnly: false) == "Google Chrome")
    }

    @Test func factsKeepTheScanUntilForgotten() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "zy-apps-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Self.makeApp(root, "Figma", ["CFBundleName": "Figma", "CFBundleIdentifier": "com.figma.Desktop"])
        let facts = MacVocabularyFacts(roots: [root])
        #expect(await facts.installedApps().map(\.name) == ["Figma"])
        try Self.makeApp(root, "Notion", ["CFBundleName": "Notion", "CFBundleIdentifier": "notion.id"])
        #expect(await facts.installedApps().map(\.name) == ["Figma"])
        facts.forgetInstalledApps()
        #expect(await facts.installedApps().map(\.name) == ["Figma", "Notion"])
    }
}
