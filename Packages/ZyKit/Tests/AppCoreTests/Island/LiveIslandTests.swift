import AppCore
import Foundation
import Testing

/// The island during a live conversation: who receives the data is shown
/// in every stage, who is talking whenever it runs, and confirmations,
/// questions and pauses come back to it.
@Suite struct LiveIslandTests {
    func confirmRequest() -> ConfirmRequest {
        IslandPresenterTests().confirmRequest()
    }

    /// Connected at 100.
    func live() -> IslandPresenter {
        var p = IslandPresenter()
        p.beginLive(recipient: "OpenAI", at: 99)
        p.applyLive(.connected, at: 100)
        return p
    }

    @Test func theOfferNamesTheRecipientAndCancelGoesBackToIdle() {
        var p = IslandPresenter()
        let offered = p.offerLive(recipient: "Google", needsConsent: true)
        #expect(offered)
        #expect(p.phase == .live)
        #expect(p.live?.recipient == "Google")
        #expect(p.live?.stage == .offer(needsConsent: true))
        #expect(!p.liveActive)
        #expect(p.elapsed(at: 50) == 0)
        p.endLive()
        #expect(p.phase == .idle)
        #expect(p.live == nil)
    }

    @Test func noOfferWhileATaskRuns() {
        var p = IslandPresenterTests().working()
        let offered = p.offerLive(recipient: "Google", needsConsent: false)
        #expect(!offered)
        #expect(p.phase == .acting)
        #expect(p.live == nil)
    }

    @Test func whoIsTalkingFollowsTheVoices() {
        var p = live()
        #expect(p.live?.stage == .on)
        #expect(p.live?.speaker(at: 100) == .nobody)
        // Two pieces of 0.6 s queued at 101: the model talks until 102.2.
        p.applyLive(.modelVoice(seconds: 0.6), at: 101)
        p.applyLive(.modelVoice(seconds: 0.6), at: 101)
        #expect(p.live?.speaker(at: 102) == .model)
        #expect(p.live?.speaker(at: 102.3) == .nobody)
        // The user talks over it: the user wins at once and the model's
        // remaining voice is forgotten.
        p.applyLive(.modelVoice(seconds: 5), at: 103)
        p.applyLive(.userSpeaking(true), at: 103.5)
        #expect(p.live?.speaker(at: 103.5) == .user)
        p.applyLive(.modelStopped, at: 103.5)
        p.applyLive(.userSpeaking(false), at: 104)
        #expect(p.live?.speaker(at: 104) == .nobody)
        p.applyLive(.userSaid("open Mail", final: true), at: 104)
        #expect(p.live?.latest == "open Mail")
        p.applyLive(.modelSaid("Opening Mail."), at: 105)
        #expect(p.live?.latest == "Opening Mail.")
        #expect(p.elapsed(at: 160) == 60)
    }

    @Test func nobodyTalksWhileConnectingOrReconnecting() {
        var p = IslandPresenter()
        p.beginLive(recipient: "Google", at: 10)
        #expect(p.live?.stage == .connecting)
        #expect(p.liveActive)
        p.applyLive(.connected, at: 11)
        p.applyLive(.userSpeaking(true), at: 12)
        p.applyLive(.reconnecting(attempt: 1), at: 13)
        #expect(p.live?.stage == .reconnecting(attempt: 1))
        #expect(p.live?.speaker(at: 13) == .nobody)
        #expect(p.live?.recipient == "Google")
        p.applyLive(.resumed, at: 15)
        #expect(p.live?.stage == .on)
    }

    @Test func aConfirmationDuringLiveKeepsTheRecipientAndReturnsToLive() {
        var p = live()
        let r = confirmRequest()
        p.applyLive(.engine(.confirm(r)), at: 110)
        #expect(p.phase == .confirm)
        #expect(p.live?.recipient == "OpenAI")
        #expect(p.liveActive)
        let answered = p.answerConfirm(r.id)
        #expect(answered)
        #expect(p.phase == .live)
    }

    @Test func aQuestionDuringLiveReturnsToLive() {
        var p = live()
        let q = QuestionRequest(question: "Which Zhang Wei?", options: ["Finance", "Design"])
        p.applyLive(.engine(.question(q)), at: 110)
        #expect(p.phase == .question)
        let answered = p.answerQuestion(q.id)
        #expect(answered)
        #expect(p.phase == .live)
    }

    @Test func aCapturePauseDuringLiveShowsAndReturnsToLive() {
        var p = live()
        p.applyLive(.engine(.notice(.captureHeld(.cannotMask))), at: 110)
        #expect(p.phase == .capturePaused)
        #expect(p.live != nil)
        p.applyLive(.engine(.notice(.captureResumed)), at: 111)
        #expect(p.phase == .live)
    }

    @Test func aLiveConversationIsNeitherDismissedNorReplacedByTheTextBox() {
        var p = live()
        p.dismiss()
        p.openInput()
        #expect(p.phase == .live)
        #expect(p.liveActive)
    }

    @Test func escapeTwiceStopsALiveConversation() {
        var p = live()
        let first = p.escape(at: 200)
        let second = p.escape(at: 200.3)
        #expect(first == .collapse)
        #expect(second == .stop)
    }

    @Test func endedByTheUserTheIslandGoesIdle() {
        for reason in [LiveEnd.byUser, .stopped] {
            var p = live()
            p.applyLive(.ended(reason), at: 120)
            #expect(p.phase == .idle)
            #expect(p.live == nil)
        }
    }

    @Test func endedOnItsOwnTheReasonStaysUntilClosed() {
        for reason in [LiveEnd.quiet, .lost, .microphone, .refused] {
            var p = live()
            _ = p.takeAnnouncements()
            p.applyLive(.ended(reason), at: 120)
            #expect(p.phase == .live)
            #expect(p.live?.stage == .ended(reason))
            #expect(!p.liveActive)
            #expect(p.live?.recipient == "OpenAI")
            let said = p.takeAnnouncements()
            #expect(said.contains { $0.text == IslandPresenter.liveEndText(reason, recipient: "OpenAI") && $0.high })
            // Nothing more changes it once ended.
            p.applyLive(.userSpeaking(true), at: 121)
            #expect(p.live?.userSpeaking == false)
            p.dismiss()
            #expect(p.phase == .idle)
            #expect(p.live == nil)
        }
    }

    @Test func aConfirmationOpenWhenItEndsIsWithdrawn() {
        var p = live()
        p.applyLive(.engine(.confirm(confirmRequest())), at: 110)
        p.applyLive(.ended(.lost), at: 111)
        #expect(p.confirm == nil)
        #expect(p.phase == .live)
    }

    @Test func unavailableShowsWhyWithoutStarting() {
        var p = IslandPresenter()
        p.liveUnavailable(recipient: "", .unavailable)
        #expect(p.phase == .live)
        #expect(p.live?.stage == .ended(.unavailable))
        #expect(!p.liveActive)
    }

    @Test func everyEndReasonHasEnglishAndChineseText() {
        let strings = IslandStringsTests()
        for reason in LiveEnd.allCases {
            let text = IslandPresenter.liveEndText(reason, recipient: "OpenAI")
            strings.check(text.key, args: text.args.count)
        }
    }
}
