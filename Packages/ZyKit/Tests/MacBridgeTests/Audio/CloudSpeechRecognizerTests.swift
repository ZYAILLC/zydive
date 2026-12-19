import Foundation
import Synchronization
import Testing
import TestSupport

@testable import MacBridge

/// Cloud recognition (OpenAI) with on-device recognition alongside: the
/// guess shows while speaking, the cloud's text replaces it, and a cloud
/// failure keeps the guess. No network: the cloud is a closure here.
@Suite struct CloudSpeechRecognizerTests {
    let zh = Locale(identifier: "zh-CN")

    final class CloudLog: Sendable {
        let calls = Mutex<[(wav: Data, hints: [String])]>([])
        var all: [(wav: Data, hints: [String])] { calls.withLock { $0 } }
    }

    private func collect(_ session: any RecognitionSession) -> Task<(updates: [TranscriptUpdate], failed: Bool), Never> {
        Task {
            var updates: [TranscriptUpdate] = []
            do {
                for try await u in session.transcripts { updates.append(u) }
                return (updates, false)
            } catch {
                return (updates, true)
            }
        }
    }

    private func text(_ updates: [TranscriptUpdate]) -> String {
        var a = TranscriptAccumulator()
        for u in updates { a.apply(u) }
        return a.text
    }

    @Test func theCloudsTextReplacesTheGuessAndGetsTheWholeRecording() async throws {
        let local = ScriptedRecognizer(behavior: .hang, readyAtOnce: true)
        let log = CloudLog()
        let recognizer = CloudSpeechRecognizer(local: local) { wav, hints in
            log.calls.withLock { $0.append((wav, hints)) }
            return "打開備忘錄，新建一條筆記"
        }
        let session = try await recognizer.makeSession(locale: zh, contextualStrings: ["备忘录", "Safari"])
        #expect(session.settleBudget == 15)
        let results = collect(session)
        let chunks = Tone.numbered(10)
        for c in chunks { session.feed(c) }
        let scripted = try #require(await local.waitForSession())
        #expect(scripted.fed.count == 10)
        scripted.guess("打开备")
        session.finishInput()
        let (updates, failed) = await results.value
        #expect(!failed)
        #expect(updates.first == TranscriptUpdate(text: "打开备", isFinal: false))
        #expect(updates.last == TranscriptUpdate(text: "打开备忘录，新建一条笔记", isFinal: true, replacesAll: true))
        // Simplified, as the user speaks simplified Chinese.
        #expect(text(updates) == "打开备忘录，新建一条笔记")
        let call = try #require(log.all.first)
        #expect(call.hints == ["备忘录", "Safari"])
        #expect(call.wav.count == 44 + chunks.reduce(0) { $0 + $1.samples.count } * 2)
        #expect(scripted.cancelled)
    }

    @Test func whenTheCloudFailsTheGuessStands() async throws {
        let local = ScriptedRecognizer(behavior: .transcribe(["Open Safari"]), readyAtOnce: true)
        let recognizer = CloudSpeechRecognizer(local: local) { _, _ in throw URLError(.notConnectedToInternet) }
        let session = try await recognizer.makeSession(locale: zh, contextualStrings: [])
        let results = collect(session)
        for c in Tone.numbered(5) { session.feed(c) }
        session.finishInput()
        let (updates, failed) = await results.value
        #expect(!failed)
        #expect(text(updates) == "Open Safari")
    }

    @Test func whenTheCloudFailsAndNothingWasHeardHereRecognitionFailed() async throws {
        let local = ScriptedRecognizer(behavior: .transcribe([]), readyAtOnce: true)
        let recognizer = CloudSpeechRecognizer(local: local) { _, _ in throw URLError(.timedOut) }
        let session = try await recognizer.makeSession(locale: zh, contextualStrings: [])
        let results = collect(session)
        session.feed(Tone.numbered(1)[0])
        session.finishInput()
        let (updates, failed) = await results.value
        #expect(failed)
        #expect(updates.isEmpty)
    }

    @Test func withoutOnDeviceRecognitionTheCloudStillListens() async throws {
        // The on-device model is missing for this language.
        let local = ScriptedRecognizer(behavior: .fail(.modelNotInstalled), readyAtOnce: true)
        let recognizer = CloudSpeechRecognizer(local: local) { _, _ in "Open Notes" }
        let session = try await recognizer.makeSession(locale: Locale(identifier: "en-US"), contextualStrings: [])
        let results = collect(session)
        session.feed(Tone.numbered(1)[0])
        session.finishInput()
        let (updates, failed) = await results.value
        #expect(!failed)
        #expect(text(updates) == "Open Notes")
    }

    @Test func cancellingDropsTheCloudsLateAnswer() async throws {
        let gate = AsyncGate()
        let recognizer = CloudSpeechRecognizer(local: nil) { _, _ in
            await gate.wait()
            return "too late"
        }
        let session = try await recognizer.makeSession(locale: zh, contextualStrings: [])
        let results = collect(session)
        session.feed(Tone.numbered(1)[0])
        session.finishInput()
        await session.cancel()
        gate.open()
        let (updates, _) = await results.value
        #expect(updates.isEmpty)
    }

    @Test func pushToTalkWaitsForTheCloudLongerThanForThisMac() async throws {
        let clock = TestClock()
        let mic = ScriptedMicrophone(initial: Tone.chunks(seconds: 1))
        let local = ScriptedRecognizer(behavior: .hang, readyAtOnce: true)
        let gate = AsyncGate()
        let recognizer = CloudSpeechRecognizer(local: local) { _, _ in
            await gate.wait()
            return "帮我打开 Safari"
        }
        let ptt = PushToTalk(microphone: mic, recognizer: recognizer, clock: clock)
        await ptt.keyDown(locale: zh)
        _ = await local.waitForSession()
        let outcome = Task { await ptt.keyUp() }
        // Well past this Mac's half-second budget, the cloud is still awaited.
        for _ in 0..<40 {
            await Task.yield()
            clock.advance(by: 0.1)
        }
        gate.open()
        #expect(await outcome.value == .heard("帮我打开 Safari", reachedTimeLimit: false))
    }

    @Test func traditionalAndSimplifiedFollowTheSpeakingLanguage() {
        #expect(ChineseScript.normalize("打開備忘錄", traditional: false) == "打开备忘录")
        #expect(ChineseScript.normalize("打开备忘录", traditional: true) == "打開備忘錄")
        #expect(ChineseScript.normalize("Open Safari", traditional: false) == "Open Safari")
        #expect(ChineseScript.normalize("用 Safari 搜尋", traditional: false) == "用 Safari 搜寻")
        #expect(ChineseScript.prefersTraditional(Locale(identifier: "zh-TW")))
        #expect(ChineseScript.prefersTraditional(Locale(identifier: "zh-HK")))
        #expect(!ChineseScript.prefersTraditional(Locale(identifier: "zh-CN")))
        #expect(!ChineseScript.prefersTraditional(Locale(identifier: "en-US")))
    }

    @Test func theRecordingIsAPlainWAVFile() {
        let wav = WAVFile.encode([1, -1, 300], sampleRate: 16_000)
        #expect(wav.count == 44 + 6)
        #expect(String(decoding: wav[0..<4], as: UTF8.self) == "RIFF")
        #expect(String(decoding: wav[8..<16], as: UTF8.self) == "WAVEfmt ")
        func u32(_ at: Int) -> UInt32 { wav[at..<at + 4].enumerated().reduce(0) { $0 | UInt32($1.element) << (8 * $1.offset) } }
        func u16(_ at: Int) -> UInt16 { UInt16(wav[at]) | UInt16(wav[at + 1]) << 8 }
        #expect(u32(4) == 36 + 6)
        #expect(u16(20) == 1 && u16(22) == 1)  // PCM, mono
        #expect(u32(24) == 16_000 && u32(28) == 32_000)
        #expect(u16(34) == 16)
        #expect(String(decoding: wav[36..<40], as: UTF8.self) == "data")
        #expect(u32(40) == 6)
        #expect(Array(wav[44...]) == [1, 0, 0xFF, 0xFF, 0x2C, 0x01])
    }

    @Test func aReplacingUpdateSettlesTheWholeTranscript() {
        var a = TranscriptAccumulator()
        a.apply(TranscriptUpdate(text: "open", isFinal: true))
        a.apply(TranscriptUpdate(text: "sa", isFinal: false))
        a.apply(TranscriptUpdate(text: "Open Safari", isFinal: true, replacesAll: true))
        #expect(a.text == "Open Safari")
        a.apply(TranscriptUpdate(text: "", isFinal: true, replacesAll: true))
        #expect(a.text == "")
    }

    @Test func theChosenRecognizerIsReadAtEachRecording() async throws {
        let first = ScriptedRecognizer(behavior: .transcribe(["a"]), readyAtOnce: true)
        let second = ScriptedRecognizer(behavior: .transcribe(["b"]), readyAtOnce: true)
        let chosen = ChosenRecognizer(first)
        _ = try await chosen.makeSession(locale: zh, contextualStrings: [])
        chosen.use(second)
        _ = try await chosen.makeSession(locale: zh, contextualStrings: [])
        #expect(first.locales.count == 1)
        #expect(second.locales.count == 1)
    }
}

/// Opens once; everyone waiting goes on.
final class AsyncGate: Sendable {
    private let state = Mutex<(open: Bool, waiters: [CheckedContinuation<Void, Never>])>((false, []))

    func wait() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let now = state.withLock { s -> Bool in
                if s.open { return true }
                s.waiters.append(c)
                return false
            }
            if now { c.resume() }
        }
    }

    func open() {
        let waiters = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.open = true
            defer { s.waiters = [] }
            return s.waiters
        }
        for w in waiters { w.resume() }
    }
}
