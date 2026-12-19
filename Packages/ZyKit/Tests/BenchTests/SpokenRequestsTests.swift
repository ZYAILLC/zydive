import AppCore
import Foundation
import MacBridge
import Synchronization
import TestSupport
import Testing

@testable import Bench

/// `--voice`: requests said aloud into audio and heard by a recognizer; the
/// task runs on what was heard, and the report shows how it was heard.
@Suite struct SpokenRequestsTests {
    /// Hears every recording as `reply(heardSoFar)`; counts the audio it got.
    final class EchoRecognizer: SpeechRecognizing {
        let reply: @Sendable (Int) -> String
        let samples = Mutex(0)
        init(reply: @escaping @Sendable (Int) -> String) { self.reply = reply }

        func makeSession(locale: Locale, contextualStrings: [String]) async throws -> any RecognitionSession {
            EchoSession(owner: self)
        }
    }

    final class EchoSession: RecognitionSession {
        let transcripts: AsyncThrowingStream<TranscriptUpdate, any Error>
        let sink: AsyncThrowingStream<TranscriptUpdate, any Error>.Continuation
        let owner: EchoRecognizer
        init(owner: EchoRecognizer) {
            self.owner = owner
            (transcripts, sink) = AsyncThrowingStream.makeStream(of: TranscriptUpdate.self)
        }
        func feed(_ chunk: AudioChunk) { owner.samples.withLock { $0 += chunk.samples.count } }
        func finishInput() {
            let n = owner.samples.withLock { $0 }
            sink.yield(TranscriptUpdate(text: owner.reply(n), isFinal: true))
            sink.finish()
        }
        func cancel() async { sink.finish() }
    }

    @Test func errorRateIgnoresCaseSpacesAndPunctuation() {
        #expect(SpokenCheck(said: "Search for Jev, open the second result", heard: "search for jev open the second result.", recognizeMs: 1).exact)
        #expect(SpokenCheck(said: "搜索 Jev，打开第二个结果", heard: "搜索Jev打开第二个结果", recognizeMs: 1).exact)
        let one = SpokenCheck(said: "周四三点可以", heard: "周四3点可以", recognizeMs: 1)
        #expect(abs(one.errorRate - 1.0 / 6) < 1e-9)
        #expect(SpokenCheck(said: "abc", heard: "", recognizeMs: 1).errorRate == 1)
        #expect(SpokenCheck(said: "", heard: "", recognizeMs: 1).errorRate == 0)
    }

    @Test func mixedSentencesAreSplitBetweenTheTwoVoices() {
        let runs = Speaker.runs("Send 张伟 from Design the message “Thursday at 3 works for me”")
        #expect(runs.map(\.chinese) == [false, true, false])
        #expect(runs[0].text == "Send ")
        #expect(runs[1].text == "张伟 ")
        #expect(runs[2].text.hasPrefix("from Design"))
        let zh = Speaker.runs("搜索 Jev，打开第二个结果")
        #expect(zh.map(\.chinese) == [true, false, true])
        #expect(zh.map(\.text).joined() == "搜索 Jev，打开第二个结果")
    }

    @Test func readsTheVoiceOption() throws {
        #expect(try BenchOptions.parse(["--voice", "openai"]).voice == .openai)
        #expect(try BenchOptions.parse(["--voice", "system"]).voice == .system)
        #expect(try BenchOptions.parse([]).voice == nil)
        #expect(try BenchOptions.parse(["--fast"]).fast)
        #expect(try !BenchOptions.parse([]).fast)
        #expect(throws: BenchOptions.UsageError.self) { try BenchOptions.parse(["--voice", "siri"]) }
    }

    @Test(.enabled(if: SpokenRequests.unavailableReason() == nil, "needs /usr/bin/say"))
    func tasksRunOnWhatWasHeardAndTheReportShowsIt() async throws {
        let recognizer = EchoRecognizer { samples in samples > 8000 ? "Search for Jeff and open the second result" : "" }
        let voice = SpokenRequests(source: .openai, recognizer: recognizer)
        var options = BenchOptions()
        options.runs = 1
        options.tasks = [.t1]
        options.languages = [.en]
        options.instantCount = 0
        let report = await BenchRunner.run(options, model: FakeModel(), environment: SimEnvironment(timeout: 10), voice: voice)
        #expect(report.voice == .openai)
        let run = try #require(report.tasks.first)
        let spoken = try #require(run.spoken)
        #expect(spoken.said == "Search for Jev and open the second result")
        #expect(spoken.heard == "Search for Jeff and open the second result")
        #expect(!spoken.exact && spoken.errorRate > 0)
        // Over half a second of speech reached the recognizer.
        #expect(recognizer.samples.withLock { $0 } > 8000)

        let english = ReportPrinter(.english).render(report)
        #expect(english.contains("Spoken requests (heard by openai)"))
        #expect(english.contains("Search for Jeff and open the second result"))
        let chinese = ReportPrinter(.chinese).render(report)
        #expect(chinese.contains("语音请求（由 openai 识别）"))

        let back = try JSONDecoder().decode(BenchReport.self, from: try report.json())
        #expect(back.voice == .openai && back.tasks.first?.spoken == spoken)
    }

    @Test(.enabled(if: SpokenRequests.unavailableReason() == nil, "needs /usr/bin/say"))
    func nothingHeardMeansTheTaskDidNotRun() async throws {
        let voice = SpokenRequests(source: .system, recognizer: EchoRecognizer { _ in "" })
        var options = BenchOptions()
        options.runs = 1
        options.tasks = [.t4]
        options.languages = [.zh]
        options.instantCount = 0
        let report = await BenchRunner.run(options, model: FakeModel(), environment: SimEnvironment(timeout: 10), voice: voice)
        let run = try #require(report.tasks.first)
        #expect(!run.verdict.passed)
        #expect(run.verdict.problems.first?.key == .problemNotRun)
        #expect(run.spoken == nil)
    }
}
