import AppCore
import Foundation
import MacBridge
import Testing

/// The user's common words (Settings, Voice) are the first context words of
/// every recording, and an edit applies to the next recording.
@Suite struct CommonWordsVocabularyTests {
    @Test func commonWordsComeFirstAndEditsApplyToTheNextRecording() async throws {
        let store = CommonWordsStore(directory: nil)
        try store.add("Lin Yue, 飞书")
        let facts = SpeechVocabularySourceTests.facts(front: SpeechVocabularySourceTests.chrome)
        let source = SpeechVocabularySource(
            facts: facts, commonWords: { store.words }, isNeverLook: SpeechVocabularySourceTests.neverLook)
        #expect(await source.words().prefix(2) == ["Lin Yue", "飞书"])
        try store.add("Xcode")
        try store.remove("飞书")
        let next = await source.words()
        #expect(next.prefix(2) == ["Lin Yue", "Xcode"])
        #expect(!next.contains("飞书"))
    }
}
