import AppCore
import Foundation
import Testing

@Suite struct IslandPresenterTests {
    func confirmRequest(id: UUID = UUID()) -> ConfirmRequest {
        ConfirmRequest(
            id: id, kind: .send, reason: .riskyKeyCombo, title: LocalizedText("island.confirm.send.titleInApp", ["Mail"]),
            consequence: LocalizedText("island.confirm.send.consequence"),
            allowLabel: LocalizedText("island.confirm.send.allow"),
            refuseLabel: LocalizedText("island.confirm.send.refuse"), target: "Send", appName: "Mail",
            preview: nil, deadline: 40, timeout: 30)
    }

    func working(_ mode: RunMode = .background) -> IslandPresenter {
        var p = IslandPresenter()
        p.beginTask("Reply to Lin Yue", mode: mode, at: 10)
        p.apply(.state(.working), at: 10)
        return p
    }

    @Test func widthsFollowTheDesignTable() {
        let table: [IslandPhase: Double] = [
            .idle: 290, .collapsed: 290, .input: 480, .listening: 520, .acting: 470, .confirm: 470, .done: 470,
            .takeover: 400, .failed: 400, .dryRun: 400, .unverified: 400, .capturePaused: 400,
            .question: 420, .live: 420, .guide: 500,
        ]
        for phase in IslandPhase.allCases { #expect(phase.size.width == table[phase], "\(phase)") }
        #expect(IslandSize.capsule.width == 360)
    }

    /// Only the text box takes the keyboard; confirmations never do.
    @Test func onlyTheTextBoxWantsTheKeyboard() {
        #expect(IslandPhase.allCases.filter(\.wantsKeyboard) == [.input])
    }

    @Test func idleOpensIntoTheTextBoxAndEscapeClosesIt() {
        var p = IslandPresenter()
        p.openInput()
        #expect(p.phase == .input)
        let r1 = p.escape(at: 1)
        #expect(r1 == .collapse)
        #expect(p.phase == .idle)
    }

    @Test func listeningShowsWhatWasHeard() {
        var p = IslandPresenter()
        p.apply(.state(.listening), at: 0)
        p.apply(.heard("Sort the screenshots", final: false), at: 0.5)
        #expect(p.phase == .listening)
        #expect(p.transcript == "Sort the screenshots")
        #expect(!p.transcriptFinal)
        p.apply(.state(.idle), at: 1)
        #expect(p.phase == .idle)
    }

    @Test func stepsAndElapsedTimeWhileActing() {
        var p = working()
        #expect(p.phase == .acting)
        #expect(p.taskTitle == "Reply to Lin Yue")
        p.apply(.step(StepUpdate(id: 1, text: "open \"Mail\"", status: .done, durationMs: 800)), at: 11)
        p.apply(.step(StepUpdate(id: 2, text: "type", status: .active)), at: 12)
        #expect(p.steps.rows.count == 2)
        #expect(p.elapsed(at: 19) == 9)
    }

    /// Acting collapses to "2/4" once the pointer has been away 3 s, and
    /// opens again when the pointer comes back.
    @Test func collapsesWhenThePointerStaysAway() {
        var p = working()
        p.pointer(inside: true, at: 10)
        p.tick(at: 20)
        #expect(p.phase == .acting)  // the pointer is on it
        p.pointer(inside: false, at: 20)
        p.tick(at: 22.9)
        #expect(p.phase == .acting)
        p.tick(at: 23)
        #expect(p.phase == .collapsed)
        p.apply(.state(.working), at: 24)
        #expect(p.phase == .collapsed)  // a new step does not reopen it
        p.pointer(inside: true, at: 25)
        #expect(p.phase == .acting)
    }

    /// Ticks that change nothing say so (the app then leaves the views alone).
    @Test func quietTicksReportNoChange() {
        var p = IslandPresenter()
        let t1 = p.tick(at: 1)
        #expect(!t1)
        let t2 = p.tick(at: 2)
        #expect(!t2)
        p.openInput()
        let t3 = p.tick(at: 3)
        #expect(t3)  // noted the new phase
        let t4 = p.tick(at: 4)
        #expect(!t4)
        p = working()
        let t5 = p.tick(at: 10)
        #expect(t5)
        let t6 = p.tick(at: 11)
        #expect(!t6)
        let t7 = p.tick(at: 13)
        #expect(t7)  // collapsed
        #expect(p.phase == .collapsed)
    }

    @Test func confirmationsExpandAndAreAnsweredOnce() {
        var p = working()
        p.pointer(inside: false, at: 10)
        p.tick(at: 10)
        p.tick(at: 14)
        #expect(p.phase == .collapsed)
        _ = p.takeAnnouncements()
        let r = confirmRequest()
        p.apply(.state(.confirming), at: 15)
        p.apply(.confirm(r), at: 15)
        #expect(p.phase == .confirm)
        #expect(p.confirm?.id == r.id)
        let said = p.takeAnnouncements()
        #expect(said == [IslandAnnouncement(r.title, high: true)])
        let r2 = p.answerConfirm(r.id)
        #expect(r2)
        let r3 = p.answerConfirm(r.id)
        #expect(!r3)  // a second click or ⌘Return does nothing
        #expect(p.confirm == nil)
        #expect(p.phase == .acting)
        let r4 = p.answerConfirm(UUID())
        #expect(!r4)
    }

    @Test func questionsAreAnnouncedAndAnsweredOnce() {
        var p = working()
        let q = QuestionRequest(question: "Which Zhang Wei?", options: ["Finance", "Design", "a", "b", "c"])
        p.apply(.question(q), at: 12)
        #expect(p.phase == .question)
        #expect(p.question?.options.count == 4)
        let said = p.takeAnnouncements()
        #expect(said.contains(IslandAnnouncement(
            LocalizedText("island.announce.question", ["Which Zhang Wei?"]), high: true)))
        let r5 = p.answerQuestion(q.id)
        #expect(r5)
        let r6 = p.answerQuestion(q.id)
        #expect(!r6)
        #expect(p.phase == .acting)
    }

    @Test func takingOverPausesUntilContinue() {
        var p = working(.takeover)
        p.apply(.confirm(confirmRequest()), at: 12)
        p.apply(.paused(.userTookOver), at: 13)
        #expect(p.phase == .takeover)
        #expect(p.confirm == nil)  // a pause withdraws the open confirmation
        let r1 = p.resume(at: 14.5)
        #expect(r1)
        #expect(p.phase == .acting)
        p.apply(.paused(.confirmUnanswered), at: 14)
        #expect(p.phase == .takeover)
        #expect(IslandPresenter.pauseKey(.confirmUnanswered) == "island.takeover.unanswered")
        p.apply(.state(.working), at: 15)
        #expect(p.phase == .acting)
    }

    /// After taking over, Continue works only once the user kept the mouse
    /// and keyboard still for 1.5 s; it never continues by itself.
    @Test func continueWaitsUntilTheUserKeptStillForASecondAndAHalf() {
        var p = working(.takeover)
        p.apply(.paused(.userTookOver), at: 20)
        #expect(!p.continueReady)
        #expect(!p.canContinue(at: 21))
        let r2 = p.resume(at: 21)
        #expect(!r2, "too soon after the takeover")
        #expect(p.phase == .takeover)
        // Still moving at 21.2 (seen at 21.4): the wait starts over.
        let r3 = p.userInput(idleFor: 0.2, at: 21.4)
        #expect(!r3)
        #expect(!p.canContinue(at: 22.6))
        p.tick(at: 22.6)
        #expect(!p.continueReady)
        // Still since 21.2: ready at 22.7, and the tick says so.
        let r4 = p.tick(at: 22.75)
        #expect(r4)
        #expect(p.continueReady)
        // Nothing continues by itself.
        p.tick(at: 40)
        #expect(p.phase == .takeover)
        let r5 = p.resume(at: 40)
        #expect(r5)
        #expect(p.phase == .acting)
        #expect(p.continueReady)
    }

    @Test func otherPausesContinueAtOnce() {
        var p = working(.takeover)
        p.apply(.paused(.confirmUnanswered), at: 20)
        #expect(p.continueReady && p.canContinue(at: 20))
        let r6 = p.resume(at: 20)
        #expect(r6)
        var q = working()
        q.apply(.notice(.captureHeld(.cannotMask)), at: 12)
        #expect(q.continueReady)
        let r10 = q.resume(at: 12)
        #expect(r10)
    }

    /// A task model that cannot be used says which and why on the failed
    /// card; the next task starts without it.
    @Test func aModelProblemNamesTheVendorUntilTheNextTask() {
        var p = working()
        p.apply(.notice(.modelFailed(vendor: "chatgpt", .fatal)), at: 12)
        p.apply(.finished(TaskOutcome(state: .failed, summary: nil, failure: nil, reason: .modelFailed)), at: 12)
        #expect(p.phase == .failed)
        #expect(p.modelProblem == ModelProblem(vendor: "chatgpt", signIn: true))
        p.beginTask("again", mode: .background, at: 20)
        #expect(p.modelProblem == nil)
        var q = working()
        q.apply(.notice(.modelFailed(vendor: "openai", .network)), at: 12)
        #expect(q.modelProblem == ModelProblem(vendor: "openai", signIn: false))
    }

    /// A limit (rounds, time, no progress) ends the task as failed with
    /// Continue offered; Continue shows the task working again with its
    /// steps kept. Other failures offer only Try again.
    @Test func aTaskStoppedByALimitCanContinueFromTheFailedCard() {
        var p = working()
        p.apply(.step(StepUpdate(id: 1, text: "Click Reply", status: .done)), at: 11)
        p.apply(
            .finished(TaskOutcome(state: .failed, summary: nil, failure: nil, reason: .roundLimit, actionsDone: 1)),
            at: 12)
        #expect(p.phase == .failed)
        #expect(p.canContinueAfterLimit)
        #expect(p.outcome?.reason == .roundLimit && p.outcome?.actionsDone == 1)
        let continued = p.resume(at: 13)
        #expect(continued)
        #expect(p.phase == .acting)
        #expect(p.outcome == nil && !p.canContinueAfterLimit)
        #expect(p.steps.rows.count == 1, "the steps done so far stay listed")
        // The engine confirms; the task can be stopped and fail again as usual.
        p.apply(.state(.starting), at: 13)
        #expect(p.phase == .acting)
        p.apply(.finished(TaskOutcome(state: .failed, summary: nil, failure: .notFound, reason: .failures)), at: 20)
        #expect(p.phase == .failed)
        #expect(!p.canContinueAfterLimit)
        let again = p.resume(at: 21)
        #expect(!again, "a failure that is not a limit is not continued")
        #expect(p.phase == .failed)

        for reason in [EndReason.timeLimit, .noProgress] {
            var q = working()
            q.apply(.finished(TaskOutcome(state: .failed, summary: nil, failure: nil, reason: reason, actionsDone: 0)), at: 12)
            #expect(q.canContinueAfterLimit, "\(reason)")
        }
        var plain = working()
        plain.apply(.finished(TaskOutcome(state: .failed, summary: nil, failure: nil)), at: 12)
        #expect(!plain.canContinueAfterLimit)
    }

    @Test func movingAgainBeforeContinueKeepsItDisabled() {
        var p = working(.takeover)
        p.apply(.paused(.userTookOver), at: 0)
        let r7 = p.userInput(idleFor: 0, at: 1.6)
        #expect(r7 == false)
        #expect(!p.continueReady)
        let r8 = p.resume(at: 2.0)
        #expect(!r8)
        let r9 = p.resume(at: 3.1)
        #expect(r9)
    }

    @Test func capturePausesNameTheirReason() {
        var p = working()
        p.apply(.notice(.captureHeld(.cannotMask)), at: 12)
        #expect(p.phase == .capturePaused)
        #expect(p.capturePause == .passwordField)
        let said = p.takeAnnouncements()
        #expect(said.last == IslandAnnouncement(LocalizedText("island.capturePaused.passwordField"), high: true))
        p.apply(.notice(.captureResumed), at: 13)
        #expect(p.phase == .acting)
        p.apply(.notice(.captureHeld(.screenLocked)), at: 14)
        p.apply(.paused(.captureHeld), at: 14)
        #expect(p.capturePause == .locked)
        #expect(p.phase == .capturePaused)
        p.apply(.notice(.captureResumed), at: 15)
        #expect(p.phase == .capturePaused)  // the task still waits for Continue
        p.apply(.paused(.secureInput), at: 16)
        #expect(p.capturePause == .secureInput)
        #expect(!CapturePause.screenRecordingOff.canContinue)
        #expect(CapturePause(.permissionMissing) == .screenRecordingOff)
        #expect(CapturePause(.sourceGone) == .sharedAppGone)
    }

    /// Without a task a capture notice changes nothing on screen.
    @Test func captureNoticesWithoutATaskStayIdle() {
        var p = IslandPresenter()
        p.apply(.notice(.captureHeld(.screenLocked)), at: 1)
        #expect(p.phase == .idle)
    }

    @Test func doneClosesItselfUnlessThePointerIsOnIt() {
        var p = working()
        p.apply(.answer(AnswerCard(title: nil, body: "Thursday 3:00–3:30 pm")), at: 18)
        p.apply(.finished(TaskOutcome(state: .done, summary: "Replied", failure: nil)), at: 20)
        #expect(p.phase == .done)
        #expect(p.answer?.body == "Thursday 3:00–3:30 pm")
        p.tick(at: 27.9)
        #expect(p.phase == .done)
        p.pointer(inside: true, at: 27.9)
        p.tick(at: 40)
        #expect(p.phase == .done)  // never while the pointer is on it
        p.pointer(inside: false, at: 40)
        p.tick(at: 47.9)
        #expect(p.phase == .done)
        p.tick(at: 48)
        #expect(p.phase == .idle)
        #expect(p.answer == nil)
    }

    @Test func outcomesPickTheirState() {
        var p = working()
        p.apply(.finished(TaskOutcome(state: .unverified, summary: nil, failure: nil)), at: 20)
        #expect(p.phase == .unverified)
        p = working()
        p.apply(.finished(TaskOutcome(state: .failed, summary: nil, failure: .notFound)), at: 20)
        #expect(p.phase == .failed)
        #expect(p.outcome?.failure == .notFound)
        let said = p.takeAnnouncements()
        #expect(said.last == IslandAnnouncement(LocalizedText("island.failed.title"), high: true))
        p = working()
        p.apply(.finished(TaskOutcome(state: .stopped, summary: nil, failure: nil)), at: 20)
        #expect(p.phase == .idle)
    }

    @Test func aDryRunEndsReadyToRun() {
        var p = working(.dryRun)
        #expect(p.phase == .dryRun)
        p.apply(.step(StepUpdate(id: 1, text: "press #2", status: .pending)), at: 11)
        p.apply(.step(StepUpdate(id: 2, text: "press cmd+return", status: .confirming)), at: 11)
        p.apply(.finished(TaskOutcome(state: .done, summary: nil, failure: nil)), at: 12)
        #expect(p.phase == .dryRun)
        #expect(p.dryRunReady)
        #expect(p.steps.rows.map(\.asks) == [false, true])
    }

    @Test func guideShowsTheLatestExplanation() {
        var p = working(.guide)
        #expect(p.phase == .guide)
        p.apply(.say("Click Export in the File menu"), at: 11)
        #expect(p.lastSaid == "Click Export in the File menu")
    }

    @Test func liveNamesTheRecipient() {
        var p = IslandPresenter()
        p.beginLive(recipient: "Google", at: 5)
        #expect(p.phase == .live)
        #expect(p.live?.recipient == "Google")
        #expect(p.elapsed(at: 65) == 60)  // the conversation's length
        p.endLive()
        #expect(p.phase == .idle)
    }

    /// Esc collapses; Esc twice within 0.6 s stops the running task.
    @Test func escapeTwiceStops() {
        var p = working()
        let r7 = p.escape(at: 11)
        #expect(r7 == .collapse)
        #expect(p.phase == .collapsed)
        let r8 = p.escape(at: 11.5)
        #expect(r8 == .stop)
        let r9 = p.escape(at: 13)
        #expect(r9 == .collapse)
        let r10 = p.escape(at: 14)
        #expect(r10 == .collapse)  // 1 s apart: not a double press
        var idle = IslandPresenter()
        let r11 = idle.escape(at: 1)
        #expect(r11 == .none)
        let r12 = idle.escape(at: 1.1)
        #expect(r12 == .none)  // nothing to stop
    }

    /// Closing never ends a running task: only Stop does.
    @Test func dismissDoesNotDropARunningTask() {
        var p = working()
        p.dismiss()
        #expect(p.phase == .acting)
    }
}
