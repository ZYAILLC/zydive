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
