import AppCore
import Foundation
import Testing

@testable import MacBridge

/// What is read aloud from a piece of text: the first paragraph, as plain words.
@Suite struct ReadAloudTextTests {
    @Test func onlyTheFirstParagraphIsRead() {
        let answer = """
            ## Your storage

            You have 120 GB free
            on the startup disk.

            The largest folder is Downloads.
            """
        #expect(ReadAloudText.spoken(answer) == "You have 120 GB free on the startup disk.")
        #expect(ReadAloudText.spoken("第一段。\n\n第二段。") == "第一段。")
    }

    @Test func codeIsNeverReadAndMarkupIsFlattened() {
        let text = """
            ```
            rm -rf build
            ```

            Run **Clean Build** from the `Product` menu, see [the guide](https://example.com/guide).
            """
        #expect(ReadAloudText.spoken(text) == "Run Clean Build from the Product menu, see the guide.")
    }

    @Test func bareWebAddressesAreLeftOut() {
        #expect(ReadAloudText.spoken("I opened https://example.com/a?b=c for you.") == "I opened for you.")
        #expect(ReadAloudText.spoken("https://example.com") == nil)
    }

    @Test func aListWithoutParagraphsReadsItsFirstItem() {
        #expect(ReadAloudText.spoken("- Open Settings\n- Click General") == "Open Settings")
        #expect(ReadAloudText.spoken("1. 打开设置\n2. 点通用") == "打开设置")
    }

    @Test func nothingToReadGivesNil() {
        #expect(ReadAloudText.spoken("") == nil)
        #expect(ReadAloudText.spoken("   \n\n ") == nil)
        #expect(ReadAloudText.spoken("```\ncode only\n```") == nil)
        #expect(ReadAloudText.spoken("---") == nil)
    }

    @Test func aLongParagraphIsCutAtASentenceEnd() throws {
        let sentence = "This sentence is here to make the paragraph long. "
        let long = String(repeating: sentence, count: 20)
        let spoken = try #require(ReadAloudText.spoken(long))
        #expect(spoken.count <= ReadAloudText.maxCharacters)
        #expect(spoken.hasSuffix("long."))
        let chinese = String(repeating: "这一句话用来让段落变得很长。", count: 40)
        let cut = try #require(ReadAloudText.spoken(chinese))
        #expect(cut.count <= ReadAloudText.maxCharacters)
        #expect(cut.hasSuffix("。"))
        // No sentence end at all: cut at a space and marked.
        let words = String(repeating: "word ", count: 200)
        let w = try #require(ReadAloudText.spoken(words))
        #expect(w.hasSuffix("…"))
        #expect(w.count <= ReadAloudText.maxCharacters + 1)
    }

    @Test func theAnswerCardTextComesFromItsDrawingLine() throws {
        // The canonical line the engine reports, as the parser writes it.
        let parsed = try #require(
            CommandParser.parse(#"answer 40 60 "Two results:\nthe first is best.""#, width: 1280, height: 800)?.parsed)
        #expect(ReadAloudText.answerText(fromDrawLine: parsed.canonical) == "Two results:\nthe first is best.")
        // On an element: the line needs the element table to parse.
        #expect(ReadAloudText.answerText(fromDrawLine: #"answer #4 "Use \"Save\" here""#) == #"Use "Save" here"#)
        // Other drawings and empty cards are not read.
        #expect(ReadAloudText.answerText(fromDrawLine: #"label 10 10 "Click here""#) == nil)
        #expect(ReadAloudText.answerText(fromDrawLine: "box 10 10 50 50") == nil)
        #expect(ReadAloudText.answerText(fromDrawLine: "answer") == nil)
        #expect(ReadAloudText.answerText(fromDrawLine: #"answers "x""#) == nil)
    }
}

/// Which language a text is in, and which voice reads it.
@Suite struct SpokenLanguageTests {
    @Test func chineseIsToldByItsCharactersEvenWithEnglishNames() {
        #expect(SpokenLanguage.detect("好的，我已经打开了 Safari。") == "zh-Hans")
        #expect(SpokenLanguage.detect("打开 Chrome") == "zh-Hans")
        #expect(SpokenLanguage.detect("設定已經完成，請檢查。") == "zh-Hant")
        #expect(SpokenLanguage.detect("これはテストです") == "ja")
        #expect(SpokenLanguage.detect("설정이 완료되었습니다") == "ko")
    }

    @Test func otherLanguagesComeFromTheRecognizer() {
        #expect(SpokenLanguage.detect("Done, I opened Safari and found the file.") == "en")
        #expect(SpokenLanguage.detect("J'ai ouvert le fichier dans le dossier Documents.") == "fr")
        // English with one Chinese word is still English.
        #expect(SpokenLanguage.detect("Open the app called 微信 and tap Send") == "en")
    }

    @Test func unclearTextGivesNil() {
        #expect(SpokenLanguage.detect("OK") == nil)
        #expect(SpokenLanguage.detect("42") == nil)
        #expect(SpokenLanguage.detect("") == nil)
    }

    @Test func speechLocalesForChineseScripts() {
        #expect(SpokenLanguage.speechLocale(for: "zh-Hans") == "zh-CN")
        #expect(SpokenLanguage.speechLocale(for: "zh-Hant") == "zh-TW")
        #expect(SpokenLanguage.speechLocale(for: "zh-Hant-HK") == "zh-HK")
        #expect(SpokenLanguage.speechLocale(for: "en") == "en")
    }

    let voices = TestVoices.all
    let defaults = TestVoices.defaults

    func pick(_ language: String, preferred: String? = nil, region: String? = nil, voices: [SpeechVoice]? = nil)
        -> String?
    {
        VoicePicker.pick(
            language: language, voices: voices ?? self.voices, preferred: preferred,
            systemDefault: defaults[SpokenLanguage.speechLocale(for: language)], region: region)
    }

    @Test func theVoiceSpeaksTheTextsLanguage() {
        #expect(pick("zh-Hans") == TestVoices.tingting.identifier)
        #expect(pick("zh-Hant") == TestVoices.meijia.identifier)
        #expect(pick("ja") == TestVoices.kyoko.identifier)
        // No preference: the system default for the language.
        #expect(pick("en") == TestVoices.daniel.identifier)
        // The user's region picks the accent.
        #expect(pick("en", region: "US") == TestVoices.samantha.identifier)
        #expect(pick("en-GB", region: "US") == TestVoices.daniel.identifier)
        // Nothing installed for the language.
        #expect(pick("fr") == nil)
    }

    @Test func theChosenVoiceIsUsedOnlyForItsOwnLanguage() {
        #expect(pick("en", preferred: TestVoices.samantha.identifier) == TestVoices.samantha.identifier)
        #expect(pick("zh-Hans", preferred: TestVoices.samantha.identifier) == TestVoices.tingting.identifier)
        // A voice of the other Chinese script still reads Chinese when chosen.
        #expect(pick("zh-Hans", preferred: TestVoices.meijia.identifier) == TestVoices.meijia.identifier)
        // A voice that is no longer installed is ignored.
        #expect(pick("en", preferred: "voice.gone") == TestVoices.daniel.identifier)
    }

    @Test func higherQualityWinsAndJokeVoicesNeverDo() {
        let premium = SpeechVoice(identifier: "voice.zh-CN.Lilian", name: "Lilian", language: "zh-CN", quality: 3)
        #expect(pick("zh-Hans", voices: voices + [premium]) == premium.identifier)
        // Bells is premium quality but a joke voice.
        #expect(pick("en", region: "US", voices: [TestVoices.bells, TestVoices.samantha]) == TestVoices.samantha.identifier)
        #expect(pick("en", voices: [TestVoices.bells]) == nil)
        let personal = SpeechVoice(
            identifier: "voice.personal", name: "Me", language: "en-US", quality: 3, isPersonal: true)
        #expect(pick("en", voices: [personal, TestVoices.samantha]) == TestVoices.samantha.identifier)
        // Chosen on purpose, the personal voice is used.
        #expect(pick("en", preferred: personal.identifier, voices: [personal]) == personal.identifier)
    }
}
