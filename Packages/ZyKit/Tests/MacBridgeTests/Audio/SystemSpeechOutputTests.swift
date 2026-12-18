import AppCore
import Foundation
import Synchronization
import Testing
import TestSupport

@testable import MacBridge

/// The real `AVSpeechSynthesizer`, read at volume 0 so nothing is heard:
/// how fast reading stops. Measured from the stop call to the synthesizer
/// reporting it is no longer speaking.
@Suite(.serialized) struct SystemSpeechOutputTests {
    static let budgetMs = 50.0
    static let longEnglish = String(
        repeating: "This paragraph is long so that reading it takes many seconds. ", count: 6)

    func reader(_ output: SystemSpeechOutput) -> ReadAloud {
        let reader = ReadAloud(output: output, fallbackLanguage: { "en" }, region: "US")
        var settings = VoiceSettings()
        settings.readAnswersAloud = true
        reader.apply(settings)
        return reader
    }

    @Test func theInstalledVoicesIncludeEnglishAndChinese() throws {
        let output = SystemSpeechOutput(volume: 0)
        let voices = output.voices()
        #expect(voices.contains { $0.language.hasPrefix("en") })
        // The system default for a language speaks that language.
        let zh = try #require(output.defaultVoice(for: "zh-Hans"))
        #expect(voices.first { $0.identifier == zh }?.language.hasPrefix("zh") == true)
        let picked = VoicePicker.pick(
            language: "zh-Hans", voices: voices, preferred: nil, systemDefault: zh, region: nil)
        #expect(voices.first { $0.identifier == picked }?.language.hasPrefix("zh") == true)
    }

    @Test func escStopsRealSpeechWithin50Milliseconds() async throws {
        let output = SystemSpeechOutput(volume: 0)
        let reader = reader(output)
        var latencies: [Double] = []
        for _ in 0..<5 {
            reader.read(Self.longEnglish)
            #expect(await pollUntil(seconds: 10) { output.isSpeaking }, "the synthesizer never started")
            try await Task.sleep(nanoseconds: 150_000_000)  // mid-sentence
            let pressed = DispatchTime.now().uptimeNanoseconds
            reader.stop(.escape)
            let silent = await pollUntil(seconds: 2) { !output.isSpeaking }
            let at = DispatchTime.now().uptimeNanoseconds
            #expect(silent)
            latencies.append(elapsedMs(from: pressed, to: at))
        }
        let worst = latencies.max() ?? 0
        print("read-aloud stop on Esc (real synthesizer, volume 0): median \(String(format: "%.2f", middleValue(latencies))) ms, worst \(String(format: "%.2f", worst)) ms over \(latencies.count) runs")
        #expect(worst < Self.budgetMs)
    }

    @Test func theStopSwitchStopsRealSpeechWithin50Milliseconds() async throws {
        let output = SystemSpeechOutput(volume: 0)
        let reader = reader(output)
        let stopSwitch = StopSwitch()
        reader.attach(to: stopSwitch)
        var latencies: [Double] = []
        for _ in 0..<3 {
            stopSwitch.rearm()
            reader.read(Self.longEnglish)
            #expect(await pollUntil(seconds: 10) { output.isSpeaking }, "the synthesizer never started")
            try await Task.sleep(nanoseconds: 150_000_000)
            let tripped = DispatchTime.now().uptimeNanoseconds
            let sequence = stopSwitch.trip(.stopButton)
            let silent = await pollUntil(seconds: 2) { !output.isSpeaking }
            let at = DispatchTime.now().uptimeNanoseconds
            #expect(silent)
            latencies.append(elapsedMs(from: tripped, to: at))
            await sequence?.value
            // Still silent after the whole stop sequence; nothing new starts.
            reader.read("Not read while stopped.")
            try await Task.sleep(nanoseconds: 50_000_000)
            #expect(!output.isSpeaking)
        }
        let worst = latencies.max() ?? 0
        print("read-aloud stop on the stop switch (real synthesizer, volume 0): median \(String(format: "%.2f", middleValue(latencies))) ms, worst \(String(format: "%.2f", worst)) ms over \(latencies.count) runs")
        #expect(worst < Self.budgetMs)
    }

    @Test func readingToTheEndStartsWhatWaits() async throws {
        // Two short texts: the second waits for the first, then is read too.
        let output = SystemSpeechOutput(volume: 0)
        let reader = reader(output)
        reader.read("One.")
        reader.read("Two.")
        #expect(reader.isBusy)
        #expect(await pollUntil(seconds: 15) { !reader.isBusy }, "the synthesizer never reported the end")
        #expect(!output.isSpeaking)
    }

    @Test func anUtteranceStoppedBeforeItStartsNeverSpeaks() async throws {
        let output = SystemSpeechOutput(volume: 0)
        let ended = Mutex<[(UInt64, Bool)]>([])
        // Both calls are queued before either runs: the stop is certainly
        // made before the utterance's turn comes, however busy the machine.
        output.withQueueHeld {
            output.speak(Utterance(id: 1, text: Self.longEnglish, voiceIdentifier: nil, language: "en")) { id, done in
                ended.withLock { $0.append((id, done)) }
            }
            output.stopNow()
        }
        var everSpoke = false
        for _ in 0..<30 {
            if output.isSpeaking { everSpoke = true }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(!everSpoke)
        #expect(await pollUntil(seconds: 2) { !ended.withLock { $0 }.isEmpty })
        #expect(ended.withLock { $0.map(\.0) } == [1])
        #expect(ended.withLock { $0.map(\.1) } == [false])
    }

    @Test func aStoppedUtteranceEndsOnceAsNotCompleted() async throws {
        let output = SystemSpeechOutput(volume: 0)
        let ended = Mutex<[(UInt64, Bool)]>([])
        output.speak(Utterance(id: 7, text: Self.longEnglish, voiceIdentifier: nil, language: "en")) { id, done in
            ended.withLock { $0.append((id, done)) }
        }
        #expect(await pollUntil(seconds: 10) { output.isSpeaking })
        output.stopNow()
        #expect(await pollUntil(seconds: 2) { !ended.withLock { $0 }.isEmpty })
        // The synthesizer's own cancel report comes later and is not a second end.
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(ended.withLock { $0.map(\.0) } == [7])
        #expect(ended.withLock { $0.map(\.1) } == [false])
    }
}

/// Audible reading on the real speakers. Live only (ZY_LIVE_TESTS=1): it
/// makes sound, which would disturb whoever is using the Mac.
@Suite(.serialized) struct ReadAloudLiveTests {
    @Test(.enabled(if: LiveTests.ready("ReadAloudLiveTests.audibleReadingStopsOnEscWithin50Milliseconds")))
    func audibleReadingStopsOnEscWithin50Milliseconds() async throws {
        let output = SystemSpeechOutput()
        let reader = ReadAloud(output: output)
        var settings = VoiceSettings()
        settings.readAnswersAloud = true
        reader.apply(settings)
        var latencies: [Double] = []
        for text in [
            "This is an answer being read aloud. It stops as soon as you press Escape.",
            "这是正在朗读的回答。按下 Esc 就会立刻停止。",
        ] {
            reader.read(text)
            #expect(await pollUntil(seconds: 10) { output.isSpeaking })
            try await Task.sleep(nanoseconds: 1_200_000_000)
            let pressed = DispatchTime.now().uptimeNanoseconds
            reader.stop(.escape)
            #expect(await pollUntil(seconds: 2) { !output.isSpeaking })
            latencies.append(elapsedMs(from: pressed, to: DispatchTime.now().uptimeNanoseconds))
        }
        print("read-aloud stop on Esc (real synthesizer, audible): worst \(String(format: "%.2f", latencies.max() ?? 0)) ms")
        #expect((latencies.max() ?? 0) < SystemSpeechOutputTests.budgetMs)
    }
}
