import Foundation
import Testing
import TestSupport

@testable import MacBridge

/// Push-to-talk with a scripted microphone and recognizer and the manual
/// clock: no device, no model, no real waiting.
@Suite struct PushToTalkTests {
    let en = Locale(identifier: "en-US")

    struct Rig {
        let log = CallLog()
        let clock = TestClock()
        let mic: ScriptedMicrophone
        let recognizer: ScriptedRecognizer
        let ptt: PushToTalk
        let events: EventRecorder

        init(
            initial: [AudioChunk] = [], authorization: MicAuthorization = .authorized,
            behavior: ScriptedRecognizer.Behavior = .transcribe(["Open Safari"]), readyAtOnce: Bool = false,
            limits: PushToTalk.Limits = .standard
        ) {
            mic = ScriptedMicrophone(authorization: authorization, initial: initial, log: log)
            recognizer = ScriptedRecognizer(behavior: behavior, readyAtOnce: readyAtOnce, log: log)
            ptt = PushToTalk(microphone: mic, recognizer: recognizer, clock: clock, limits: limits)
            events = EventRecorder(ptt.events)
        }
    }

    @Test func theMicrophoneOpensBeforeTheRecognizerIsReady() async throws {
        let rig = Rig()
        let started = await rig.ptt.keyDown(locale: en)
        #expect(started)
        #expect(rig.mic.isOpen)
        #expect(await rig.recognizer.waitUntilLoading())
        // Speech while the model loads is held, not lost.
        rig.mic.speak(Tone.numbered(15))  // 0.3 s
        #expect(abs(await rig.ptt.heldSeconds - 0.3) < 1e-9)
        let order = rig.log.all
        let micStart = try #require(order.firstIndex(of: "mic.start"))
        let loading = try #require(order.firstIndex(of: "recognizer.loading"))
        #expect(micStart < loading)
        #expect(!order.contains("recognizer.ready"))
        await rig.ptt.cancel()
    }

    @Test func theFirstWordIsKeptWhenTheRecognizerIsSlow() async throws {
        // The first 0.3 s arrive the instant the key goes down.
        let rig = Rig(initial: Tone.numbered(15))
        await rig.ptt.keyDown(locale: en)
        #expect(await rig.recognizer.waitUntilLoading())
        rig.mic.speak(Tone.numbered(10, from: 15))
        rig.recognizer.becomeReady()
        let session = try #require(await rig.recognizer.waitForSession())
        rig.mic.speak(Tone.numbered(5, from: 25))
        // Everything, from the very first chunk, in order.
        #expect(session.fedSamples.count == 30 * 320)
        #expect(session.fed.compactMap(Tone.index) == Array(0..<30))
        #expect(await rig.ptt.heldSeconds == 0)

        let outcome = await rig.ptt.keyUp()
        #expect(outcome == .heard("Open Safari", reachedTimeLimit: false))
        #expect(await rig.events.waitForOutcomes())
        #expect(rig.events.outcomes == [.heard("Open Safari", reachedTimeLimit: false)])
    }

    @Test func releasingBeforeTheRecognizerIsReadyWaitsForItAndKeepsEverything() async throws {
        let rig = Rig(initial: Tone.numbered(20))
        await rig.ptt.keyDown(locale: en)
        #expect(await rig.recognizer.waitUntilLoading())
        let release = Task { await rig.ptt.keyUp() }
        // Not ready yet: the outcome waits; the microphone is already closed.
        for _ in 0..<500 { await Task.yield() }
        #expect(rig.events.outcomes.isEmpty)
        #expect(!rig.mic.isOpen)
        rig.recognizer.becomeReady()
        let outcome = await release.value
        #expect(outcome == .heard("Open Safari", reachedTimeLimit: false))
        let session = try #require(rig.recognizer.session)
        #expect(session.fed.compactMap(Tone.index) == Array(0..<20))
        #expect(session.finished)
    }

    @Test func eventsComeInOrderAndFinishedIsLast() async throws {
        let rig = Rig(readyAtOnce: true)
        await rig.ptt.keyDown(locale: en)
        let session = try #require(await rig.recognizer.waitForSession())
        rig.mic.speak(Tone.chunks(seconds: 0.5))
        session.guess("Open")
        session.guess("Open Saf")
        for _ in 0..<500 { await Task.yield() }
        await rig.ptt.keyUp()
        #expect(await rig.events.waitForOutcomes())
        let all = rig.events.all
        #expect(all.first == .listening)
        #expect(all.last == .finished(.heard("Open Safari", reachedTimeLimit: false)))
        #expect(all.contains(.finishing))
        #expect(rig.events.transcripts.starts(with: ["Open", "Open Saf"]))
        #expect(all.contains { if case .level = $0 { return true } else { return false } })
        #expect(await !rig.ptt.isActive)
    }

    @Test func finalizingWaitsAtMostHalfASecondAndKeepsWhatWasHeard() async throws {
        let rig = Rig(behavior: .hang, readyAtOnce: true)
        await rig.ptt.keyDown(locale: en)
        let session = try #require(await rig.recognizer.waitForSession())
        rig.mic.speak(Tone.chunks(seconds: 1))
        session.settle("Open Safari")
        session.guess("and search")
        for _ in 0..<500 { await Task.yield() }
        let released = rig.clock.now()
        let release = Task { await rig.ptt.keyUp() }
        let doneAt = await advance(rig.clock, until: { rig.events.outcomes.count == 1 }, step: 0.05, limit: 2)
        let at = try #require(doneAt)
        #expect(at - released >= 0.5 - 1e-9)
        #expect(at - released <= 0.55 + 1e-9)
        #expect(await release.value == .heard("Open Safari and search", reachedTimeLimit: false))
        #expect(session.cancelled)
    }

    @Test func silenceGivesNothingHeardWithoutWaitingForTheRecognizer() async throws {
        // The recognizer never gets ready; silence must not wait for it.
        let rig = Rig(initial: Tone.silence(seconds: 1.0, amplitude: 0.0005))
        await rig.ptt.keyDown(locale: en)
        let outcome = await rig.ptt.keyUp()
        #expect(outcome == .nothingHeard)
        #expect(outcome?.request == nil)
        #expect(rig.recognizer.session == nil)
        #expect(await rig.events.waitForOutcomes())
        #expect(rig.events.outcomes == [.nothingHeard])
        // A recognizer that becomes ready late is shut down, not left running.
        rig.recognizer.becomeReady()
        let late = try #require(await rig.recognizer.waitForSession())
        for _ in 0..<2_000 where !late.cancelled { await Task.yield() }
        #expect(late.cancelled)
    }

    @Test func speechThatYieldsNoTextIsNothingHeard() async throws {
        let rig = Rig(behavior: .transcribe(["  "]), readyAtOnce: true)
        await rig.ptt.keyDown(locale: en)
        _ = try #require(await rig.recognizer.waitForSession())
        rig.mic.speak(Tone.chunks(seconds: 0.5))
        #expect(await rig.ptt.keyUp() == .nothingHeard)
    }

    @Test func escCancelsAndDropsTheAudio() async throws {
        let rig = Rig(readyAtOnce: true)
        await rig.ptt.keyDown(locale: en)
        let session = try #require(await rig.recognizer.waitForSession())
        rig.mic.speak(Tone.chunks(seconds: 0.5))
        session.guess("Delete all")
        for _ in 0..<500 { await Task.yield() }
        await rig.ptt.cancel()
        #expect(!rig.mic.isOpen)
        #expect(await rig.events.waitForOutcomes())
        #expect(rig.events.outcomes == [.cancelled])
        for _ in 0..<2_000 where !session.cancelled { await Task.yield() }
        #expect(session.cancelled)
        #expect(!session.finished)
        // Later results and a late release change nothing.
        session.settle("Delete all files")
        #expect(await rig.ptt.keyUp() == nil)
        for _ in 0..<500 { await Task.yield() }
        #expect(rig.events.all.last == .finished(.cancelled))
        #expect(await !rig.ptt.isActive)
    }

    @Test func escWhileTheModelLoadsCancelsTheLateSession() async throws {
        let rig = Rig(initial: Tone.numbered(10))
        await rig.ptt.keyDown(locale: en)
        #expect(await rig.recognizer.waitUntilLoading())
        await rig.ptt.cancel()
        #expect(await rig.ptt.heldSeconds == 0)
        rig.recognizer.becomeReady()
        let late = try #require(await rig.recognizer.waitForSession())
        for _ in 0..<2_000 where !late.cancelled { await Task.yield() }
        #expect(late.cancelled)
        #expect(late.fed.isEmpty)
        #expect(await rig.events.waitForOutcomes())
        #expect(rig.events.outcomes == [.cancelled])
    }

    @Test func listeningStopsByItselfAfterSixtySeconds() async throws {
        let rig = Rig(readyAtOnce: true)
        await rig.ptt.keyDown(locale: en)
        _ = try #require(await rig.recognizer.waitForSession())
        rig.mic.speak(Tone.chunks(seconds: 1))
        #expect(await rig.clock.waitForSleepers(1))
        rig.clock.advance(by: 59.9)
        for _ in 0..<500 { await Task.yield() }
        #expect(rig.mic.isOpen)
        #expect(rig.events.outcomes.isEmpty)
        let doneAt = await advance(rig.clock, until: { rig.events.outcomes.count == 1 }, step: 0.05, limit: 1)
        #expect(try #require(doneAt) >= 60)
        #expect(!rig.mic.isOpen)
        #expect(rig.events.outcomes == [.heard("Open Safari", reachedTimeLimit: true)])
        // The key comes up later: nothing more happens.
        #expect(await rig.ptt.keyUp() == nil)
        #expect(rig.events.outcomes.count == 1)
    }

    @Test func aFirstHoldAsksForMicrophoneAccessAndRecordsNothing() async {
        let rig = Rig(authorization: .notDetermined)
        #expect(await rig.ptt.keyDown(locale: en) == false)
        #expect(rig.mic.starts == 0)
        #expect(await rig.events.waitForOutcomes())
        #expect(rig.events.outcomes == [.failed(.microphonePermissionNeeded)])
        for _ in 0..<2_000 where rig.mic.accessRequests == 0 { await Task.yield() }
        #expect(rig.mic.accessRequests == 1)
        #expect(await !rig.ptt.isActive)
    }

    @Test func deniedMicrophoneIsReportedWithoutPrompting() async {
        let rig = Rig(authorization: .denied)
        #expect(await rig.ptt.keyDown(locale: en) == false)
        #expect(rig.mic.starts == 0)
        for _ in 0..<500 { await Task.yield() }
        #expect(rig.mic.accessRequests == 0)
        #expect(await rig.events.waitForOutcomes())
        #expect(rig.events.outcomes == [.failed(.microphoneDenied)])
    }

    @Test func aMicrophoneThatCannotOpenIsReported() async {
        let rig = Rig()
        rig.mic.failNextStart()
        #expect(await rig.ptt.keyDown(locale: en) == false)
        #expect(await rig.events.waitForOutcomes())
        #expect(rig.events.outcomes == [.failed(.microphoneUnavailable)])
        #expect(rig.recognizer.locales.isEmpty)
    }

    @Test(arguments: [VoiceFailure.modelNotInstalled, .unsupportedLanguage, .recognitionFailed])
    func recognizerFailuresAreReported(_ failure: VoiceFailure) async {
        let rig = Rig(initial: Tone.chunks(seconds: 0.5), behavior: .fail(failure), readyAtOnce: true)
        await rig.ptt.keyDown(locale: en)
        #expect(await rig.ptt.keyUp() == .failed(failure))
    }

    @Test func aRecognizerThatNeverGetsReadyTimesOut() async throws {
        let rig = Rig(initial: Tone.chunks(seconds: 0.5))
        await rig.ptt.keyDown(locale: en)
        let release = Task { await rig.ptt.keyUp() }
        let doneAt = await advance(rig.clock, until: { rig.events.outcomes.count == 1 }, step: 0.5, limit: 12)
        #expect(try #require(doneAt) >= rig.ptt.limits.readyTimeout)
        #expect(await release.value == .failed(.recognizerUnavailable))
    }

    @Test func aRecognizerErrorAfterSomeTextKeepsTheText() async throws {
        let rig = Rig(behavior: .hang, readyAtOnce: true)
        await rig.ptt.keyDown(locale: en)
        let session = try #require(await rig.recognizer.waitForSession())
        rig.mic.speak(Tone.chunks(seconds: 0.5))
        session.settle("Open Notes")
        session.fail()
        #expect(await rig.ptt.keyUp() == .heard("Open Notes", reachedTimeLimit: false))
    }

    @Test func aRecognizerErrorWithNoTextIsAFailure() async throws {
        let rig = Rig(behavior: .hang, readyAtOnce: true)
        await rig.ptt.keyDown(locale: en)
        let session = try #require(await rig.recognizer.waitForSession())
        rig.mic.speak(Tone.chunks(seconds: 0.5))
        session.fail()
        #expect(await rig.ptt.keyUp() == .failed(.recognitionFailed))
    }

    @Test func contextualStringsReachTheRecognizerAfterTheMicrophoneOpens() async throws {
        let rig = Rig(readyAtOnce: true)
        let log = rig.log
        await rig.ptt.keyDown(locale: Locale(identifier: "zh-CN")) {
            log.add("context")
            return ["GitHub", "github", "Chrome"] + (0..<150).map { "word\($0)" }
        }
        _ = try #require(await rig.recognizer.waitForSession())
        #expect(rig.recognizer.locales == ["zh-CN"])
        let context = try #require(rig.recognizer.contexts.first)
        #expect(context.count == ContextualStrings.limit)
        #expect(Array(context.prefix(2)) == ["GitHub", "Chrome"])
        let order = rig.log.all
        #expect(try #require(order.firstIndex(of: "mic.start")) < (try #require(order.firstIndex(of: "context"))))
        await rig.ptt.cancel()
    }

    @Test func aSecondKeyDownWhileListeningIsIgnoredAndANewHoldWorksAfterwards() async throws {
        let rig = Rig(readyAtOnce: true)
        #expect(await rig.ptt.keyDown(locale: en))
        #expect(await rig.ptt.keyDown(locale: en) == false)  // key repeat
        #expect(rig.mic.starts == 1)
        rig.mic.speak(Tone.chunks(seconds: 0.5))
        _ = try #require(await rig.recognizer.waitForSession())
        #expect(await rig.ptt.keyUp() == .heard("Open Safari", reachedTimeLimit: false))
        #expect(await rig.ptt.keyDown(locale: en))
        #expect(rig.mic.starts == 2)
        await rig.ptt.cancel()
    }
}
