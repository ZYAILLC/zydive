import AppCore
import CoreGraphics
import Foundation
import Synchronization
import Testing
import TestSupport

@testable import MacBridge

/// Reading aloud with a recording output: what is read, in which voice, and
/// that every way of stopping works at once. No sound.
@Suite struct ReadAloudTests {
    struct Rig {
        let output: RecordingSpeechOutput
        let reader: ReadAloud

        init(on: Bool = true, voice: String? = nil, fallback: String = "en", region: String? = "US", log: CallLog? = nil) {
            output = RecordingSpeechOutput(log: log)
            reader = ReadAloud(output: output, fallbackLanguage: { fallback }, region: region)
            var settings = VoiceSettings()
            settings.readAnswersAloud = on
            settings.voiceIdentifier = voice
            reader.apply(settings)
        }

        /// Reads `event`, then lets the current utterance end.
        func readThrough(_ event: EngineEvent) {
            reader.handle(event)
            output.finishCurrent()
        }
    }

    // MARK: - What is read

    @Test func readingIsOffByDefault() {
        #expect(VoiceSettings().readAnswersAloud == false)
        let output = RecordingSpeechOutput()
        let reader = ReadAloud(output: output)
        #expect(!reader.isEnabled)
        reader.handle(.say("Opening Safari"))
        reader.handle(.answer(AnswerCard(title: nil, body: "An answer")))
        reader.handle(.finished(TaskOutcome(state: .done, summary: "Done", failure: nil)))
        #expect(output.spoken.isEmpty)
    }

    @Test func onlySayDoneAndTheAnswerAreRead() {
        let rig = Rig()
        let ignored: [EngineEvent] = [
            .state(.working), .heard("open safari", final: true),
            .step(StepUpdate(id: 1, text: "Click Send", status: .done)),
            .question(QuestionRequest(question: "Which file?", options: ["A", "B"])),
            .notice(.noVisibleChange), .paused(.userTookOver),
            .draw(DrawOp(line: #"label 10 10 "Click here""#)),
            .finished(TaskOutcome(state: .failed, summary: "Could not open it", failure: nil)),
            .finished(TaskOutcome(state: .unverified, summary: "Sent the mail", failure: nil)),
        ]
        for event in ignored { rig.readThrough(event) }
        #expect(rig.output.spoken.isEmpty)

        rig.readThrough(.say("Opening Safari now."))
        rig.readThrough(.answer(AnswerCard(title: "Storage", body: "120 GB are free.\n\nDownloads is the largest.")))
        rig.readThrough(.draw(DrawOp(line: #"answer 30 40 "It is the blue button.\n\nIt saves the file.""#)))
        rig.readThrough(.finished(TaskOutcome(state: .done, summary: "Safari is open.", failure: nil)))
        #expect(
            rig.output.texts == [
                "Opening Safari now.", "120 GB are free.", "It is the blue button.", "Safari is open.",
            ])
    }

    @Test func theVoiceFollowsTheLanguageOfEachText() {
        let rig = Rig(fallback: "zh-Hans")
        rig.readThrough(.say("好的，正在打开 Safari。"))
        rig.readThrough(.say("Opening Safari."))
        rig.readThrough(.say("設定已經完成。"))
        rig.readThrough(.say("OK"))  // unclear: the user's language
        let spoken = rig.output.spoken
        #expect(spoken.map(\.language) == ["zh-Hans", "en", "zh-Hant", "zh-Hans"])
        #expect(
            spoken.map(\.voiceIdentifier) == [
                TestVoices.tingting.identifier, TestVoices.samantha.identifier, TestVoices.meijia.identifier,
                TestVoices.tingting.identifier,
            ])
    }

    @Test func theChosenVoiceReadsItsOwnLanguageOnly() {
        let rig = Rig(voice: TestVoices.daniel.identifier)
        rig.readThrough(.say("Opening Safari."))
        rig.readThrough(.say("正在打开 Safari。"))
        #expect(rig.output.spoken.map(\.voiceIdentifier) == [TestVoices.daniel.identifier, TestVoices.tingting.identifier])
    }

    @Test func oneTextAtATimeAndTheLatestWaitingWins() {
        let rig = Rig()
        rig.reader.handle(.say("First."))
        rig.reader.handle(.say("Second."))
        rig.reader.handle(.say("Third."))
        #expect(rig.output.texts == ["First."])
        rig.output.finishCurrent()
        #expect(rig.output.texts == ["First.", "Third."])
        rig.output.finishCurrent()
        #expect(!rig.reader.isBusy)
    }

    // MARK: - Stopping

    @Test func escStopsAtOnceAndDropsWhatWaits() async {
        let rig = Rig()
        rig.reader.handle(.say("First."))
        rig.reader.handle(.say("Second."))
        #expect(rig.reader.stop(.escape))
        #expect(rig.output.stops == 1)
        #expect(!rig.reader.isBusy)
        #expect(rig.reader.lastStop == .escape)
        // The stopped utterance's end arrives later and starts nothing.
        try? await Task.sleep(nanoseconds: 20_000_000)
        #expect(rig.output.texts == ["First."])
        // Esc does not turn reading off: the next message is read.
        rig.reader.handle(.say("Third."))
        #expect(rig.output.texts == ["First.", "Third."])
    }

    @Test func escOnTheKeyTapStopsReadingWithinAMillisecondOrSo() async throws {
        // The real key monitor logic fed synthetic Esc presses; its
        // `onEscape` handler is where the app stops reading.
        let rig = Rig()
        let stop = InputStopSignal()
        let relay = StopRelay(input: stop, release: {})
        let reader = rig.reader
        let tap = UserInputTap(
            clock: SystemSessionClock(), input: stop, relay: relay, taps: FakeEventTaps(), desktop: .none,
            handlers: .init(onEscape: { reader.stop(.escape) }))
        var latencies: [Double] = []
        for i in 0..<50 {
            rig.reader.handle(.say("Message number \(i)."))
            #expect(rig.reader.isBusy)
            let esc = SyntheticEvents.key(53, down: true)
            let pressed = DispatchTime.now().uptimeNanoseconds
            tap.process(.keyDown, esc)
            let stoppedAt = try #require(rig.output.lastStopTime)
            latencies.append(elapsedMs(from: pressed, to: stoppedAt))
            #expect(!rig.reader.isBusy)
            tap.process(.keyUp, SyntheticEvents.key(53, down: false))
            // Esc pressed twice stops everything; let the double-press window pass.
            tap.resetStop()
            relay.reset()
        }
        let worst = latencies.max() ?? 0
        print("read-aloud stop on Esc (key tap to output stop, recording output): median \(String(format: "%.3f", middleValue(latencies))) ms, worst \(String(format: "%.3f", worst)) ms over \(latencies.count) presses")
        #expect(worst < 50)
        #expect(rig.output.stops == 50)
    }

    @Test func talkingStopsReadingAndNothingIsReadUntilTheUserIsDone() {
        let rig = Rig()
        rig.reader.handle(.say("First."))
        rig.reader.talkStarted()
        #expect(rig.output.stops == 1)
        #expect(rig.reader.lastStop == .userTalking)
        #expect(!rig.reader.isBusy)
        rig.reader.handle(.say("Said while the user talks."))
        #expect(rig.output.texts == ["First."])
        rig.reader.talkEnded()
        rig.reader.handle(.say("After."))
        #expect(rig.output.texts == ["First.", "After."])
    }

    @Test func pushToTalkStopsReadingBeforeTheMicrophoneOpens() async throws {
        let log = CallLog()
        let rig = Rig(log: log)
        let mic = ScriptedMicrophone(log: log)
        let ptt = PushToTalk(
            microphone: mic, recognizer: ScriptedRecognizer(readyAtOnce: true, log: log), clock: TestClock(),
            observer: rig.reader)
        let events = EventRecorder(ptt.events)
        rig.reader.handle(.say("A long answer being read."))
        #expect(await ptt.keyDown(locale: Locale(identifier: "en-US")))
        let order = log.all
        let speechStop = try #require(order.firstIndex(of: "speech.stop"))
        let micStart = try #require(order.firstIndex(of: "mic.start"))
        #expect(speechStop < micStart)
        #expect(!rig.reader.isBusy)
        // Nothing is read into the open microphone.
        rig.reader.handle(.say("A message while listening."))
        #expect(rig.output.texts == ["A long answer being read."])
        // Esc ends the recording; reading works again.
        await ptt.cancel()
        #expect(await events.waitForOutcomes())
        rig.reader.handle(.say("Back again."))
        #expect(rig.output.texts.last == "Back again.")
    }

    @Test func aRecordingThatCannotStartDoesNotLeaveReadingMuted() async {
        let rig = Rig()
        let ptt = PushToTalk(
            microphone: ScriptedMicrophone(authorization: .denied), recognizer: ScriptedRecognizer(),
            clock: TestClock(), observer: rig.reader)
        rig.reader.handle(.say("Being read."))
        #expect(await !ptt.keyDown(locale: Locale(identifier: "en-US")))
        #expect(rig.output.stops == 1)
        rig.reader.handle(.say("Read again."))
        #expect(rig.output.texts == ["Being read.", "Read again."])
    }

    @Test func theStopSwitchStopsReadingBeforeTripReturns() async throws {
        let rig = Rig()
        let stopSwitch = StopSwitch()
        rig.reader.attach(to: stopSwitch)
        rig.reader.handle(.say("First."))
        rig.reader.handle(.say("Second."))
        let tripped = DispatchTime.now().uptimeNanoseconds
        let sequence = try #require(stopSwitch.trip(.doubleEscape))
        // Already stopped on the tripping thread, before any stage ran.
        let stoppedAt = try #require(rig.output.lastStopTime)
        #expect(!rig.reader.isBusy)
        #expect(rig.reader.lastStop == .stopSwitch)
        print("read-aloud stop on the stop switch (trip to output stop, recording output): \(String(format: "%.3f", elapsedMs(from: tripped, to: stoppedAt))) ms")
        await sequence.value
        // The speech stage stopped it again (harmless).
        #expect(rig.output.stops == 2)
        // Nothing is read while the switch stays tripped.
        rig.reader.handle(.say("After the stop."))
        #expect(rig.output.texts == ["First."])
        stopSwitch.rearm()
        rig.reader.handle(.say("Next task."))
        #expect(rig.output.texts == ["First.", "Next task."])
    }

    /// The done summary is read after the task ended and its key watch
    /// stopped. Wired as the app does (the stop relay trips the stop
    /// switch, reading listens to the switch), the Stop button or the stop
    /// shortcut still silences it.
    @Test func theDoneSummaryStopsOnTheStopButtonAfterTheTaskEnded() async throws {
        let rig = Rig()
        let stopSwitch = StopSwitch()
        rig.reader.attach(to: stopSwitch)
        let input = InputStopSignal()
        let relay = StopRelay(input: input, release: {}, rest: { cause in
            stopSwitch.trip(cause == .doubleEscape ? .doubleEscape : .stopButton)
        })
        rig.reader.handle(.finished(TaskOutcome(state: .done, summary: "Your note is saved.", failure: nil)))
        #expect(rig.reader.isBusy)
        #expect(relay.trigger(.stopButton))
        #expect(!rig.reader.isBusy)
        #expect(rig.reader.lastStop == .stopSwitch)
        #expect(rig.output.stops >= 1)
    }

    @Test func aStopWhileTheVoiceIsChosenDropsTheText() {
        let rig = Rig()
        let reader = rig.reader
        rig.output.onVoices { reader.stop(.escape) }
        reader.handle(.say("Prepared across a stop."))
        #expect(rig.output.spoken.isEmpty)
        #expect(!reader.isBusy)
    }

    @Test func turningReadingOffStopsIt() {
        let rig = Rig()
        rig.reader.handle(.say("Being read."))
        rig.reader.apply(VoiceSettings())
        #expect(rig.output.stops == 1)
        #expect(rig.reader.lastStop == .turnedOff)
        rig.reader.handle(.say("Not read."))
        #expect(rig.output.texts == ["Being read."])
    }

    @Test func aNewTaskOrAStoppedTaskEndsReading() {
        let rig = Rig()
        rig.reader.handle(.say("Old task."))
        rig.reader.handle(.state(.starting))
        #expect(rig.reader.lastStop == .newTask)
        #expect(!rig.reader.isBusy)
        rig.reader.handle(.say("New task."))
        rig.reader.handle(.finished(TaskOutcome(state: .stopped, summary: nil, failure: nil)))
        #expect(rig.reader.lastStop == .taskStopped)
        #expect(!rig.reader.isBusy)
        #expect(rig.output.stops == 2)
    }

    // MARK: - The language of unclear text

    /// Text that does not tell its language ("OK") is read in the speaking
    /// language when one is set, otherwise in the system's language.
    @Test func unclearTextFollowsTheSpeakingLanguageThenTheSystem() {
        let rig = Rig(fallback: "zh-Hans")
        rig.readThrough(.say("OK"))
        var settings = VoiceSettings()
        settings.readAnswersAloud = true
        settings.spokenLanguage = "ja-JP"
        rig.reader.apply(settings)
        rig.readThrough(.say("OK"))
        settings.spokenLanguage = nil
        rig.reader.apply(settings)
        rig.readThrough(.say("OK"))
        #expect(rig.output.spoken.map(\.language) == ["zh-Hans", "ja-JP", "zh-Hans"])
        #expect(rig.output.spoken[1].voiceIdentifier == TestVoices.kyoko.identifier)
    }

    /// Without a fallback passed in, unclear text is read in the first of
    /// the system's languages (System Settings), which the app's own
    /// interface language does not change.
    @Test func theDefaultFallbackIsTheSystemLanguage() {
        let output = RecordingSpeechOutput()
        let reader = ReadAloud(output: output)
        var settings = VoiceSettings()
        settings.readAnswersAloud = true
        reader.apply(settings)
        reader.handle(.say("OK"))
        #expect(output.spoken.map(\.language) == [SpeechLanguage.systemLanguages().first ?? "en"])
    }

    // MARK: - Busy, for the Esc watch after a task

    /// The app keeps a key watch running for Esc while something is read
    /// after the task ended; it learns when reading starts and ends.
    @Test func busyIsReportedWhenReadingStartsAndWhenItEnds() {
        let rig = Rig()
        let seen = Mutex<[Bool]>([])
        rig.reader.observeBusy { busy in seen.withLock { $0.append(busy) } }
        rig.reader.handle(.finished(TaskOutcome(state: .done, summary: "Safari is open.", failure: nil)))
        rig.reader.handle(.say("More."))
        #expect(seen.withLock { $0 } == [true], "a text waiting behind another is no change")
        rig.output.finishCurrent()
        #expect(seen.withLock { $0 } == [true], "the waiting text follows at once")
        rig.output.finishCurrent()
        #expect(seen.withLock { $0 } == [true, false])
        #expect(!rig.reader.isBusy)

        rig.reader.handle(.say("Again."))
        #expect(rig.reader.stop(.escape))
        #expect(seen.withLock { $0 } == [true, false, true, false])
        #expect(!rig.reader.stop(.escape))
        #expect(seen.withLock { $0 }.count == 4, "a stop with nothing read reports nothing")
    }
}
