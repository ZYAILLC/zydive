import Foundation
import Testing

@testable import MacBridge

@Suite struct TranscriptTests {
    @Test func guessesAreReplacedAndSettledTextIsKept() {
        var t = TranscriptAccumulator()
        t.apply(TranscriptUpdate(text: "Open", isFinal: false))
        #expect(t.text == "Open")
        t.apply(TranscriptUpdate(text: "Open Saf", isFinal: false))
        #expect(t.text == "Open Saf")
        t.apply(TranscriptUpdate(text: "Open Safari", isFinal: true))
        #expect(t.text == "Open Safari")
        t.apply(TranscriptUpdate(text: "and search", isFinal: false))
        #expect(t.text == "Open Safari and search")
        t.apply(TranscriptUpdate(text: "and search for weather.", isFinal: true))
        #expect(t.text == "Open Safari and search for weather.")
        #expect(t.volatile.isEmpty)
    }

    @Test func piecesAreJoinedByScript() {
        #expect(TranscriptAccumulator.join("Open Safari", "and search") == "Open Safari and search")
        #expect(TranscriptAccumulator.join("Open Safari ", "and") == "Open Safari and")
        #expect(TranscriptAccumulator.join("Open Safari", " and") == "Open Safari and")
        #expect(TranscriptAccumulator.join("Hello", ", world") == "Hello, world")
        #expect(TranscriptAccumulator.join("打开备忘录", "新建一条笔记") == "打开备忘录新建一条笔记")
        #expect(TranscriptAccumulator.join("打开", "Safari") == "打开Safari")
        #expect(TranscriptAccumulator.join("", "x") == "x")
    }

    @Test func blankResultsLeaveNothing() {
        var t = TranscriptAccumulator()
        t.apply(TranscriptUpdate(text: "  ", isFinal: true))
        t.apply(TranscriptUpdate(text: "", isFinal: false))
        #expect(t.text.isEmpty)
    }

    @Test func contextualStringsAreCleanedAndCapped() {
        let words = ["  Safari ", "safari", "", "GitHub", "微信", String(repeating: "x", count: 100)]
            + (0..<200).map { "app\($0)" }
        let prepared = ContextualStrings.prepare(words)
        #expect(prepared.count == ContextualStrings.limit)
        #expect(Array(prepared.prefix(3)) == ["Safari", "GitHub", "微信"])
        #expect(prepared[3] == "app0")
        #expect(ContextualStrings.prepare(["a", "b", "c"], limit: 2) == ["a", "b"])
    }

    @Test func speakingLanguageFollowsTheSettingThenTheSystem() {
        #expect(SpeechLanguage.locale(setting: "zh-CN", preferredLanguages: ["en-US"]).identifier == "zh-CN")
        #expect(SpeechLanguage.locale(setting: nil, preferredLanguages: ["zh-Hans-CN", "en-US"]).identifier == "zh-Hans-CN")
        #expect(SpeechLanguage.locale(setting: "  ", preferredLanguages: ["fr-FR"]).identifier == "fr-FR")
        #expect(SpeechLanguage.locale(setting: nil, preferredLanguages: []).identifier == "en-US")
    }

    /// A Chinese interface listens in Chinese even when the system lists
    /// English first; English (everyone's default) leaves it to the system.
    @Test func automaticFollowsANonEnglishInterfaceLanguage() {
        let englishFirst = ["en-SG", "en", "zh-Hans-SG"]
        #expect(SpeechLanguage.locale(setting: nil, interface: "zh-Hans", preferredLanguages: englishFirst).identifier == "zh-Hans-SG")
        #expect(SpeechLanguage.recognitionLocale(setting: nil, interface: "zh-Hans", preferredLanguages: englishFirst).identifier == "zh-SG")
        // The system lists no Chinese: the interface language itself.
        #expect(SpeechLanguage.recognitionLocale(setting: nil, interface: "zh-Hans", preferredLanguages: ["en-US"]).identifier == "zh-CN")
        // Traditional Chinese in the system list is not Simplified Chinese.
        #expect(SpeechLanguage.recognitionLocale(setting: nil, interface: "zh-Hans", preferredLanguages: ["zh-Hant-TW", "en-US"]).identifier == "zh-CN")
        // An English interface: the system's first language, Chinese included.
        #expect(SpeechLanguage.recognitionLocale(setting: nil, interface: "en", preferredLanguages: ["zh-Hans-CN", "en-US"]).identifier == "zh-CN")
        #expect(SpeechLanguage.recognitionLocale(setting: nil, interface: "en", preferredLanguages: englishFirst).identifier == "en-SG")
        // A chosen speaking language wins over both.
        #expect(SpeechLanguage.recognitionLocale(setting: "en-GB", interface: "zh-Hans", preferredLanguages: englishFirst).identifier == "en-GB")
        #expect(SpeechLanguage.recognitionLocale(setting: "  ", interface: "zh-Hans", preferredLanguages: ["en-US"]).identifier == "zh-CN")
    }

    /// "Follow system" listens in the system's language even when the app's
    /// own language list (`AppleLanguages` of the app's domain, which the
    /// interface language sets) says English: a Chinese system gets Chinese
    /// recognition.
    @Test func followSystemUsesTheSystemLanguageNotTheAppsOwn() {
        let system = SpeechLanguage.systemLanguages(global: { ["zh-Hans-CN", "en-US"] }, appLanguages: { ["en"] })
        #expect(system == ["zh-Hans-CN", "en-US"])
        #expect(SpeechLanguage.recognitionLocale(setting: nil, preferredLanguages: system).identifier == "zh-CN")
        #expect(SpeechLanguage.recognitionLocale(setting: "  ", preferredLanguages: system).identifier == "zh-CN")
        // A chosen language wins over the system's.
        #expect(SpeechLanguage.recognitionLocale(setting: "en-GB", preferredLanguages: system).identifier == "en-GB")
        #expect(SpeechLanguage.recognitionLocale(setting: "zh-Hant", preferredLanguages: system).identifier == "zh-TW")
        // Traditional Chinese systems listen in zh-TW, regions are kept.
        let hant = SpeechLanguage.systemLanguages(global: { ["zh-Hant-TW"] }, appLanguages: { ["en"] })
        #expect(SpeechLanguage.recognitionLocale(setting: nil, preferredLanguages: hant).identifier == "zh-TW")
        // No global list (or not a list of strings): the app's own list is all there is.
        #expect(SpeechLanguage.systemLanguages(global: { nil }, appLanguages: { ["fr-FR"] }) == ["fr-FR"])
        #expect(SpeechLanguage.systemLanguages(global: { [] as [String] }, appLanguages: { ["fr-FR"] }) == ["fr-FR"])
        #expect(SpeechLanguage.systemLanguages(global: { "zh-Hans" }, appLanguages: { ["fr-FR"] }) == ["fr-FR"])
    }

    /// Without a setting, the first language of the system list is used.
    @Test func theDefaultIsTheFirstSystemLanguage() {
        let system = SpeechLanguage.systemLanguages()
        #expect(!system.isEmpty)
        #expect(SpeechLanguage.locale(setting: nil).identifier == system[0])
    }

    @Test func onlyHeardOutcomesMakeARequest() {
        #expect(VoiceOutcome.heard("open notes", reachedTimeLimit: false).request == "open notes")
        #expect(VoiceOutcome.heard("x", reachedTimeLimit: true).request == "x")
        #expect(VoiceOutcome.nothingHeard.request == nil)
        #expect(VoiceOutcome.cancelled.request == nil)
        #expect(VoiceOutcome.failed(.modelNotInstalled).request == nil)
    }
}
