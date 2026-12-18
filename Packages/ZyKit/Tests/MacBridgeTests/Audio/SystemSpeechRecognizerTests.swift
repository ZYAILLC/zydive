import AppCore
import Foundation
import Speech
import Testing
import TestSupport

@testable import MacBridge

/// The real on-device recognizer (SpeechAnalyzer + SpeechTranscriber) on
/// synthesized English and Chinese speech. Audio comes from files, never
/// from the microphone; nothing is played aloud and no model is downloaded
/// (a missing model makes the test SKIPPED).
@Suite(.serialized) struct SystemSpeechRecognizerTests {
    static func ready(_ sample: SpeechSamples.Sample, _ test: String) async -> Bool {
        if let reason = await SpeechSamples.unavailable(sample) {
            printSkipped(test, reason: reason)
            return false
        }
        return true
    }

    static func check(_ text: String, _ sample: SpeechSamples.Sample) {
        let heard = text.lowercased()
        for word in sample.words {
            #expect(heard.contains(word), "\(word) missing from \(text)")
        }
        // The first word is the first thing heard.
        #expect(heard.hasPrefix(sample.words[0]), "transcript does not start with \(sample.words[0]): \(text)")
    }

    @Test(.enabled { await ready(SpeechSamples.english, "SystemSpeechRecognizerTests.englishFromAFile") })
    func englishFromAFile() async throws {
        try await fromAFile(SpeechSamples.english)
    }

    @Test(.enabled { await ready(SpeechSamples.chinese, "SystemSpeechRecognizerTests.chineseFromAFile") })
    func chineseFromAFile() async throws {
        try await fromAFile(SpeechSamples.chinese)
    }

    func fromAFile(_ sample: SpeechSamples.Sample) async throws {
        let url = try SpeechSamples.synthesize(sample)
        defer { SpeechSamples.remove(url) }
        let text = try await SystemSpeechRecognizer.transcribe(
            file: url, locale: sample.locale, contextualStrings: ["Safari", "Tokyo", "备忘录"])
        Self.check(text, sample)
    }

    @Test(.enabled { await ready(SpeechSamples.english, "SystemSpeechRecognizerTests.englishPushToTalkKeepsTheFirstWord") })
    func englishPushToTalkKeepsTheFirstWord() async throws {
        try await pushToTalkKeepsTheFirstWord(SpeechSamples.english)
    }

    @Test(.enabled { await ready(SpeechSamples.chinese, "SystemSpeechRecognizerTests.chinesePushToTalkKeepsTheFirstWord") })
    func chinesePushToTalkKeepsTheFirstWord() async throws {
        try await pushToTalkKeepsTheFirstWord(SpeechSamples.chinese)
    }

    /// The whole utterance arrives the instant the key goes down, long before
    /// the model is loaded: all of it goes through the pre-roll, and the
    /// first word is still recognized.
    func pushToTalkKeepsTheFirstWord(_ sample: SpeechSamples.Sample) async throws {
        let url = try SpeechSamples.synthesize(sample)
        defer { SpeechSamples.remove(url) }
        let chunks = try SpeechSamples.chunks(of: url)
        let total = chunks.reduce(0) { $0 + $1.duration }
        let ptt = PushToTalk(
            microphone: FileMicrophone(chunks: chunks, pace: .instant), recognizer: SystemSpeechRecognizer())
        let events = EventRecorder(ptt.events)
        #expect(await ptt.keyDown(locale: sample.locale) { ["Safari", "备忘录"] })
        // Everything was held while the recognizer loaded.
        #expect(abs(await ptt.heldSeconds - total) < 0.05)
        let outcome = try #require(await ptt.keyUp())
        let text = try #require(outcome.request, "no text: \(outcome)")
        Self.check(text, sample)
        #expect(events.outcomes == [outcome])
        #expect(await ptt.heldSeconds == 0)
    }

    @Test(.enabled { await ready(SpeechSamples.english, "SystemSpeechRecognizerTests.englishAtLiveSpeedSettlesQuickly") })
    func englishAtLiveSpeedSettlesQuickly() async throws {
        try await atLiveSpeed(SpeechSamples.english)
    }

    @Test(.enabled { await ready(SpeechSamples.chinese, "SystemSpeechRecognizerTests.chineseAtLiveSpeedSettlesQuickly") })
    func chineseAtLiveSpeedSettlesQuickly() async throws {
        try await atLiveSpeed(SpeechSamples.chinese)
    }

    /// Speech at the pace a person talks: text shows while speaking, and
    /// after release the last words settle within half a second.
    func atLiveSpeed(_ sample: SpeechSamples.Sample, engine: SpeechEngine = .transcriber) async throws {
        let url = try SpeechSamples.synthesize(sample)
        defer { SpeechSamples.remove(url) }
        let mic = FileMicrophone(chunks: try SpeechSamples.chunks(of: url), pace: .live(speed: 1))
        let clock = SystemSessionClock()
        let ptt = PushToTalk(microphone: mic, recognizer: SystemSpeechRecognizer(engine: engine), clock: clock)
        let events = EventRecorder(ptt.events)
        #expect(await ptt.keyDown(locale: sample.locale) { Self.vocabulary })
        await mic.waitUntilPlayed()
        let released = clock.now()
        let outcome = try #require(await ptt.keyUp())
        let settle = clock.now() - released
        print("speech settle \(sample.locale.identifier) \(engine): \(Int(settle * 1000)) ms after release")
        #expect(settle < 0.6)
        let text = try #require(outcome.request, "no text: \(outcome)")
        Self.check(text, sample)
        // Partial text was shown before the key came up.
        #expect(!events.transcripts.isEmpty)
    }

    /// SpeechAnalyzer does not need the speech recognition permission. Runs
    /// only when this process was never granted it, so a success proves the
    /// point; a process that has it cannot tell.
    @Test(.enabled {
        let status = SFSpeechRecognizer.authorizationStatus()
        guard status != .authorized else {
            printSkipped(
                "SystemSpeechRecognizerTests.speechRecognitionPermissionIsNotNeeded",
                reason: "this process already has the speech recognition permission, so it cannot show it is unneeded")
            return false
        }
        return await ready(SpeechSamples.english, "SystemSpeechRecognizerTests.speechRecognitionPermissionIsNotNeeded")
    })
    func speechRecognitionPermissionIsNotNeeded() async throws {
        let before = SFSpeechRecognizer.authorizationStatus()
        let url = try SpeechSamples.synthesize(SpeechSamples.english)
        defer { SpeechSamples.remove(url) }
        let session = try await SystemSpeechRecognizer().makeSession(
            locale: SpeechSamples.english.locale, contextualStrings: [])
        for chunk in try SpeechSamples.chunks(of: url) { session.feed(chunk) }
        session.finishInput()
        var text = TranscriptAccumulator()
        for try await update in session.transcripts { text.apply(update) }
        Self.check(text.text, SpeechSamples.english)
        // Recognition did not ask for, or need, that permission.
        #expect(SFSpeechRecognizer.authorizationStatus() == before)
    }

    static let tingting = SpeechSamples.Sample(
        locale: Locale(identifier: "zh-CN"), text: "", words: [], voices: ["Tingting"], languageCode: "zh_CN")

    static func said(_ text: String) -> SpeechSamples.Sample {
        SpeechSamples.Sample(
            locale: tingting.locale, text: text, words: [], voices: tingting.voices, languageCode: tingting.languageCode)
    }

    /// The words push-to-talk would gather on a Mac with these apps.
    static let vocabulary = SpeechVocabulary.words(
        VocabularyInputs(
            commonWords: ["GitHub", "issue"], windowTitle: "Pull requests · GitHub — Google Chrome",
            runningApps: ["Google Chrome", "Finder", "Xcode"],
            installedApps: ["Google Chrome", "Xcode", "Visual Studio Code", "Slack", "Notion", "Safari"]))

    static func listen(_ sample: SpeechSamples.Sample, engine: SpeechEngine) async throws -> String {
        let url = try SpeechSamples.synthesize(sample)
        defer { SpeechSamples.remove(url) }
        let ptt = PushToTalk(
            microphone: FileMicrophone(chunks: try SpeechSamples.chunks(of: url), pace: .instant),
            recognizer: SystemSpeechRecognizer(engine: engine))
        #expect(await ptt.keyDown(locale: sample.locale) { vocabulary })
        let outcome = try #require(await ptt.keyUp())
        return try #require(outcome.request, "no text: \(outcome)")
    }

    /// Mixed Chinese and English through push-to-talk and the default
    /// engine into an instant command: the misheard app name ("Crome") is
    /// fixed for "open X" because the text came from speech.
    @Test(.enabled { await ready(tingting, "SystemSpeechRecognizerTests.spokenOpenCommandFindsTheApp") })
    func spokenOpenCommandFindsTheApp() async throws {
        let text = try await Self.listen(Self.said("打开 Chrome"), engine: .transcriber)
        print("heard for 打开 Chrome: \(text)")
        let catalog = AppCatalog(apps: [
            InstalledApp(name: "Google Chrome"), InstalledApp(name: "Safari"), InstalledApp(name: "Xcode"),
        ])
        #expect(Instant.match(text, context: InstantContext(resolver: catalog, spoken: true)) == .open("Google Chrome"))
    }

    /// Dictation takes the contextual strings: with "Xcode" among them it
    /// hears the name the transcriber turns into "Expote".
    @Test(.enabled { await ready(tingting, "SystemSpeechRecognizerTests.dictationUsesTheVocabulary") })
    func dictationUsesTheVocabulary() async throws {
        let text = try await Self.listen(Self.said("打开 Xcode"), engine: .dictation)
        print("dictation heard for 打开 Xcode: \(text)")
        #expect(text.lowercased().contains("xcode"))
    }

    /// Dictation settles as fast after release as the transcriber.
    @Test(.enabled { await ready(SpeechSamples.chinese, "SystemSpeechRecognizerTests.dictationAtLiveSpeedSettlesQuickly") })
    func dictationAtLiveSpeedSettlesQuickly() async throws {
        try await atLiveSpeed(SpeechSamples.chinese, engine: .dictation)
    }

    @Test func anUnsupportedLanguageIsRefused() async {
        await #expect(throws: VoiceFailure.unsupportedLanguage) {
            _ = try await SystemSpeechRecognizer().makeSession(locale: Locale(identifier: "xx-YY"), contextualStrings: [])
        }
        #expect(await SystemSpeechAssets().status(for: Locale(identifier: "xx-YY")) == .unsupported)
    }

    @Test(.enabled { await ready(SpeechSamples.english, "SystemSpeechRecognizerTests.installedModelsReadAsReady") })
    func installedModelsReadAsReady() async {
        // Read-only: looks the model up, never downloads.
        #expect(await SystemSpeechAssets().status(for: Locale(identifier: "en-US")) == .installed)
        let store = SpeechModelStore()
        #expect(await store.refresh(Locale(identifier: "en-US")) == .installed)
    }
}
