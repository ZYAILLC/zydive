import Foundation
import TestSupport
import Testing

@testable import AppCore

/// The realtime model's tools on the app's own engine: names in, the one
/// command runner out.
@Suite struct LiveToolboxTests {
    typealias F = TargetFixtures

    @Test func aBatchRunsThroughTheOneRunnerAsTheLiveModel() async {
        let rig = LiveRig()
        await rig.show(F.searchEnglish)
        rig.focus(F.searchEnglish, 2)
        let result = await rig.act([
            "click @\"search field\"", "type \"Jev\"", "press return", "click @\"second result\"",
        ])
        #expect(result["ok"]?.bool == true, "\(result)")
        #expect(rig.performed == ["press #2", "type \"Jev\"", "press return", "press #10"])
        #expect(rig.input.permitOrigins == Array(repeating: .liveModel, count: 4))
        #expect(await rig.runner.sentCount == 4)
        // The island lists each line; typed text is left out.
        #expect(await realTimeUntil { rig.steps.filter { $0.status == .done }.count == 4 })
        let texts = Set(rig.steps.map(\.text))
        #expect(texts.contains("click @\"search field\""))
        #expect(!texts.contains { $0.contains("Jev") })
    }

    @Test(arguments: [
        "click 640 400", "click 640 400 right", "double 100 100", "move 10 10", "drag 1 1 50 50",
        "scroll 400 300 0 5", "rightclick 20 20", "copy 0 0 100 100",
    ])
    func rawCoordinatesAreRefused(line: String) async {
        let rig = LiveRig()
        await rig.show(F.searchEnglish)
        let result = await rig.act([line])
        #expect(result["ok"]?.bool == false)
        #expect(result["error"]?.text?.contains("never write coordinates") == true, "\(result)")
        #expect(rig.recording.calls.isEmpty)
    }

    @Test func coordinatesMixedWithANamedTargetAreRefused() async {
        let rig = LiveRig()
        await rig.show(F.searchEnglish)
        // The second point of the drag is the model's own.
        let drag = await rig.act(["drag @\"Search button\" 600 600"])
        #expect(drag["ok"]?.bool == false)
        // A scroll whose point the model wrote, with the named target as its amount.
        let scroll = await rig.act(["scroll 10 10 @\"Search button\""])
        #expect(scroll["ok"]?.bool == false)
        #expect(rig.recording.calls.isEmpty)
    }

    @Test func elementNumbersTheModelWroteAreRefused() async {
        let rig = LiveRig()
        await rig.show(F.searchEnglish)
        for line in ["press #3", "click #3", "focus #2", "type #2 \"hi\""] {
            let result = await rig.act([line])
            #expect(result["error"]?.text?.contains("never write #N") == true, "\(line): \(result)")
        }
        #expect(rig.recording.calls.isEmpty)
    }

    @Test func drawingsWithCoordinatesAreRefused() async {
        let rig = LiveRig()
        await rig.show(F.searchEnglish)
        for line in ["circle 100 100 30", "box 10 10 50 50", "point 200 200 \"here\"", "arrow 1 1 300 300"] {
            let result = await rig.call(LiveTools.draw, ["lines": .array([.string(line)])])
            #expect(result["error"]?.text?.contains("never write coordinates") == true, "\(line): \(result)")
        }
        #expect(rig.drawn.isEmpty)
    }

    @Test func namedTargetsBecomePointsOnlyWhereTheCommandNeedsOne() async {
        let rig = LiveRig()
        await rig.show(F.searchEnglish)
        let result = await rig.act([
            "double @\"Images link\"", "scroll @\"second result\" 0 5", "click @\"Settings button\" right",
            "drag @\"first result\" @\"Search field\"",
        ])
        #expect(result["ok"]?.bool == true, "\(result)")
        // Centres of #5, #10, #14 and #9 → #2.
        #expect(rig.performed == [
            "double 380 180", "scroll 490 332 0 5", "click 1165 55 right", "drag 500 252 550 138",
        ])
    }

    @Test func whenALineIsNotFoundTheRestDoesNotRun() async {
        let rig = LiveRig()
        await rig.show(F.searchEnglish)
        let result = await rig.act(["click @\"Search field\"", "click @\"Purchase button\"", "press return"])
        #expect(result["ok"]?.bool == false)
        #expect(result["error"]?.text?.contains("could not find") == true)
        #expect(result["failed"]?.text == "click @\"Purchase button\"")
        #expect(result["not_run"]?.list == [.string("press return")])
        // The names that are on screen, to pick the right one from.
        let names = result["on_screen"]?.list?.compactMap(\.text) ?? []
        #expect(names.contains { $0.localizedCaseInsensitiveContains("Search") }, "\(names)")
        #expect(names.count <= 30 && Set(names).count == names.count)
        #expect(result["done"]?.list?.count == 1)
        #expect(rig.performed == ["press #2"])
        #expect(await realTimeUntil { rig.steps.contains { $0.status == .skipped } })
        #expect(rig.steps.last?.status == .skipped)
    }

    @Test func whenTheGateRefusesALineTheRestDoesNotRun() async {
        let rig = LiveRig()
        await rig.show(F.searchEnglish)
        let result = await rig.act(["press cmd+control+q", "click @\"Search button\""])
        #expect(result["ok"]?.bool == false)
        #expect(result["error"]?.text?.hasPrefix("denied") == true, "\(result)")
        #expect(result["not_run"]?.list?.count == 1)
        #expect(rig.recording.calls.isEmpty)
    }

    @Test func aConfirmationIsShownInTheIslandAndOnlyTheUserAnswersIt() async {
        let rig = LiveRig()
        await rig.show(F.mailEnglish)
        async let result = rig.act(["click @\"Send\"", "press cmd+n"])
        #expect(await realTimeUntil { !rig.confirms.isEmpty })
        // The island shows what the toolbox sent out, over the live conversation.
        var island = IslandPresenter()
        island.beginLive(recipient: "OpenAI", at: 0)
        for e in rig.events { island.apply(e, at: 1) }
        #expect(island.phase == .confirm)
        #expect(island.confirm?.id == rig.confirms.first?.id)
        let request = await rig.answer(.allow)
        let r = await result
        #expect(request != nil)
        #expect(request?.kind == .send)
        #expect(request?.target == "Send")
        #expect(r["ok"]?.bool == true, "\(r)")
        #expect(rig.performed == ["press #14", "press cmd+n"])
        #expect(rig.steps.contains { $0.status == .confirming })
    }

    @Test func whenTheUserDeclinesTheRestDoesNotRun() async {
        let rig = LiveRig()
        await rig.show(F.mailEnglish)
        async let result = rig.act(["click @\"Send\"", "click @\"Archive\""])
        await rig.answer(.refuse)
        let r = await result
        #expect(r["ok"]?.bool == false)
        #expect(r["error"]?.text?.hasPrefix("refused") == true, "\(r)")
        #expect(r["not_run"]?.list == [.string("click @\"Archive\"")])
        #expect(rig.recording.calls.isEmpty)
    }

    @Test func noAnswerInTimeMeansTheLineDoesNotRun() async {
        let rig = LiveRig()
        await rig.show(F.mailEnglish)
        async let result = rig.act(["click @\"Send\""])
        #expect(await realTimeUntil { rig.users.waitingCount > 0 })
        rig.clock.advance(by: 31)
        let r = await result
        #expect(r["error"]?.text?.hasPrefix("confirm_timeout") == true, "\(r)")
        #expect(rig.recording.calls.isEmpty)
    }

    @Test func aBatchQueuedBehindADeclinedOneDoesNotRun() async {
        let rig = LiveRig()
        await rig.show(F.mailEnglish)
        async let first = rig.act(["click @\"Send\""])
        #expect(await realTimeUntil { rig.users.waitingCount > 0 })
        async let second = rig.act(["click @\"Archive\""])
        // The second batch waits behind the first.
        for _ in 0..<5000 where await rig.toolbox.waitingBatches == 0 { try? await Task.sleep(for: .milliseconds(1)) }
        #expect(await rig.toolbox.waitingBatches == 1)
        await rig.answer(.refuse)
        let (a, b) = await (first, second)
        #expect(a["ok"]?.bool == false)
        #expect(b["error"]?.text == LiveToolbox.queuedAfterDenial, "\(b)")
        #expect(rig.recording.calls.isEmpty)
    }

    @Test func moreThanTwelveLinesRunNothing() async {
        let rig = LiveRig()
        await rig.show(F.searchEnglish)
        let result = await rig.act(Array(repeating: "wait 10", count: 13))
        #expect(result["ok"]?.bool == false)
        #expect(result["error"]?.text?.contains("No lines ran") == true)
        #expect(rig.steps.isEmpty)
        let twelve = await rig.act(Array(repeating: "press shift", count: 12))
        #expect(twelve["ok"]?.bool == true, "\(twelve)")
        #expect(rig.performed.count == 12)
    }

    @Test func nothingRunsWhileTheConnectionIsRestored() async {
        let rig = LiveRig()
        await rig.show(F.searchEnglish)
        await rig.toolbox.setConnected(false)
        let result = await rig.act(["click @\"Search button\""])
        #expect(result["error"]?.text?.contains("connection dropped") == true)
        #expect(rig.recording.calls.isEmpty)
        await rig.toolbox.setConnected(true)
        let again = await rig.act(["click @\"Search button\""])
        #expect(again["ok"]?.bool == true)
        #expect(rig.performed == ["press #3"])
    }

    @Test func aDropDuringABatchStopsItBeforeTheNextLine() async {
        let rig = LiveRig()
        await rig.show(F.mailEnglish)
        async let result = rig.act(["click @\"Send\"", "click @\"Archive\""])
        #expect(await realTimeUntil { rig.users.waitingCount > 0 })
        await rig.toolbox.setConnected(false)
        await rig.answer(.allow)
        let r = await result
        #expect(r["error"]?.text?.contains("connection dropped") == true, "\(r)")
        #expect(rig.performed == ["press #14"])
    }

    @Test func nothingRunsAfterTheStopSwitchTripped() async {
        let rig = LiveRig()
        await rig.runner.attachStopSwitch()
        await rig.show(F.searchEnglish)
        await rig.stopSwitch.trip(.doubleEscape)?.value
        let result = await rig.act(["click @\"Search button\""])
        #expect(result["error"]?.text?.contains("stopped by the user") == true)
        let drawn = await rig.call(LiveTools.draw, ["lines": .array([.string("circle @\"Search button\"")])])
        #expect(drawn["ok"]?.bool == false)
        #expect(rig.recording.calls.isEmpty)
    }

    @Test func aDryRunSaysWhatWouldRunAndAsksNobody() async {
        let rig = LiveRig(mode: .dryRun)
        await rig.show(F.mailEnglish)
        let result = await rig.act(["click @\"Send\"", "type @\"Subject\" \"Hello\""])
        #expect(result["ok"]?.bool == true, "\(result)")
        #expect(result["done"]?.list?.first?.text?.contains("would ask the user first") == true)
        #expect(rig.recording.calls.isEmpty)
        #expect(rig.confirms.isEmpty)
    }

    @Test func explainModeRefusesEveryAction() async {
        let rig = LiveRig(mode: .guide)
        await rig.show(F.mailEnglish)
        let result = await rig.act(["click @\"Subject\"", "press return"])
        #expect(result["ok"]?.bool == false)
        #expect(result["error"]?.text?.hasPrefix("denied") == true, "\(result)")
        #expect(rig.recording.calls.isEmpty)
        // Drawing still works in explain mode.
        let drawn = await rig.call(LiveTools.draw, ["lines": .array([.string("circle @\"Send button\"")])])
        #expect(drawn["ok"]?.bool == true, "\(drawn)")
    }

    @Test func findHandsOutARefThatActCanUseLater() async {
        let rig = LiveRig()
        await rig.show(F.searchEnglish)
        let found = await rig.call(LiveTools.find, ["target": .string("the Search button")])
        #expect(found["found"]?.bool == true)
        #expect(found["ref"]?.text == "t1")
        #expect(found["label"]?.text == "button \"Search\"")
        // A new table: the same button, moved a little, under a new number.
        let moved = F.table(
            "moved",
            [
                F.el(7, "AXButton", title: "Search", 812, 124, 90, 36),
                F.el(8, "AXButton", title: "Cancel", 900, 124, 90, 36),
            ])
        await rig.show(moved)
        let used = await rig.act(["click @t1"])
        #expect(used["ok"]?.bool == true, "\(used)")
        #expect(rig.performed == ["press #7"])
        // Gone from the screen: the ref no longer works.
        await rig.show(F.table("gone", [F.el(8, "AXButton", title: "Cancel", 900, 124, 90, 36)]))
        let gone = await rig.act(["click @t1"])
        #expect(gone["error"]?.text?.contains("no longer on screen") == true)
        let unknown = await rig.act(["click @t9"])
        #expect(unknown["error"]?.text == "unknown ref t9")
        let missing = await rig.call(LiveTools.find, ["target": .string("the Purchase button")])
        #expect(missing["found"]?.bool == false)
    }

    @Test func theGrounderIsAskedOnlyWhenTheTableHasNothing() async {
        let grounder = FakeGrounder(FramePoint(x: 500, y: 500))
        let rig = LiveRig(grounder: grounder)
        await rig.show(F.searchEnglish)
        let named = await rig.act(["click @\"Search button\""])
        #expect(named["ok"]?.bool == true)
        #expect(grounder.asked.isEmpty)
        let drawn = await rig.act(["click @\"the blue square\""])
        #expect(drawn["ok"]?.bool == true, "\(drawn)")
        #expect(grounder.asked == ["the blue square"])
        #expect(rig.performed == ["press #3", "click 500 500"])
        // Typing needs an element; a place found on the picture is not one.
        let typed = await rig.act(["type @\"the blue square\" \"x\""])
        #expect(typed["ok"]?.bool == false)
        #expect(rig.performed.count == 2)
    }

    @Test func nothingIsLookedUpWhileCaptureIsHeld() async {
        let grounder = FakeGrounder(FramePoint(x: 500, y: 500))
        let rig = LiveRig(grounder: grounder)
        await rig.show(F.searchEnglish)
        await rig.frames.ingest(.held(.cannotMask))
        let result = await rig.act(["click @\"the blue square\""])
        #expect(result["error"]?.text?.contains("capture is paused") == true, "\(result)")
        let keys = await rig.act(["press cmd+a"])
        #expect(keys["ok"]?.bool == false)
        #expect(grounder.asked.isEmpty)
        #expect(rig.recording.calls.isEmpty)
    }

    @Test func aTargetThatAppearsAMomentLaterIsFound() async {
        var options = LiveRig.quick
        options.resolver.wait = 1.5
        let rig = LiveRig(options: options)
        await rig.show(F.table("empty", [F.el(1, "AXButton", title: "Cancel", 10, 10, 80, 28)]))
        async let result = rig.act(["click @\"Save button\""])
        for _ in 0..<200 { await Task.yield() }
        await rig.show(F.table("later", [F.el(4, "AXButton", title: "Save", 100, 10, 80, 28)]))
        let r = await result
        #expect(r["ok"]?.bool == true, "\(r)")
        #expect(rig.performed == ["press #4"])
    }

    @Test func passwordFieldsAreNeverTargets() async {
        let rig = LiveRig()
        await rig.show(
            F.table(
                "login",
                [
                    UIElementInfo(
                        id: 1, role: "AXTextField", subrole: "AXSecureTextField", label: "Password",
                        rect: PixelRect(x: 10, y: 10, width: 200, height: 24)),
                    F.el(2, "AXButton", title: "Sign In", 10, 50, 80, 28),
                ]))
        let result = await rig.act(["type @\"password field\" \"x\""])
        #expect(result["error"]?.text?.contains("could not find") == true, "\(result)")
        #expect(rig.recording.calls.isEmpty)
    }

    @Test func linesThatAreNotActionsGoToTheirOwnTools() async {
        let rig = LiveRig()
        await rig.show(F.searchEnglish)
        for line in ["say \"hi\"", "circle @\"Search button\"", "done \"ok\"", "note \"x\"", "point @\"Search button\""] {
            let result = await rig.act([line])
            #expect(result["error"]?.text?.contains("not an action") == true, "\(line): \(result)")
        }
        let prose = await rig.act(["Click the search button please"])
        #expect(prose["error"]?.text == "not a command line")
        // One command per item: an item with two lines runs neither.
        let twoLines = await rig.act(["click @\"Search button\"\npress return"])
        #expect(twoLines["error"]?.text == "one command per item")
        #expect(rig.recording.calls.isEmpty)
    }

    @Test func drawFindsTargetsAndNeverActs() async {
        let rig = LiveRig()
        await rig.show(F.searchEnglish)
        let result = await rig.call(
            LiveTools.draw,
            ["lines": .array([.string("circle @\"Search button\""), .string("step 1 @\"search field\" \"Type here\""), .string("clear")])])
        #expect(result["ok"]?.bool == true, "\(result)")
        #expect(await realTimeUntil { rig.drawn.count == 3 })
        #expect(rig.drawn == ["circle #3", "step 1 #2 \"Type here\"", "clear"])
        #expect(rig.recording.calls.isEmpty)
        let link = await rig.call(LiveTools.draw, ["lines": .array([.string("label @\"Search button\" \"see [this](https://example.com)\"")])])
        #expect(link["ok"]?.bool == false)
    }

    /// The overlay places a drawing only from its command and where it goes:
    /// a live drawing on an element, and a live `point`, carry both, so the
    /// app can put them on screen (and not drop them as unplaceable).
    @Test func liveDrawingsCarryWhatTheOverlayNeedsToPlaceThem() async {
        let rig = LiveRig()
        await rig.show(F.searchEnglish)
        let result = await rig.call(
            LiveTools.draw, ["lines": .array([.string("circle @\"Search button\""), .string("point @\"search field\"")])])
        #expect(result["ok"]?.bool == true, "\(result)")
        #expect(await realTimeUntil { rig.drawn.count == 2 })
        let ops = rig.events.compactMap { if case .draw(let d) = $0 { d } else { nil } }
        guard ops.count == 2 else { return }
        for op in ops {
            #expect(op.command != nil, "\(op.line)")
            #expect(op.place?.mapping != nil, "\(op.line)")
        }
        #expect(ops[0].place?.element != nil, "the circle sits on the search button")
        guard case .draw(let shape, _, let element?, _) = OverlayMark(ops[0]) else {
            Issue.record("the circle could not be placed: \(OverlayMark(ops[0]))")
            return
        }
        #expect(shape.shape == .circle)
        #expect(element.width > 0 && element.height > 0)
        guard case .point = OverlayMark(ops[1]) else {
            Issue.record("the pointer could not be placed: \(OverlayMark(ops[1]))")
            return
        }
    }

    @Test func sayShowsTheTextButNeverAsksForSecretsOrLinks() async {
        let rig = LiveRig()
        let ok = await rig.call(LiveTools.say, ["text": .string("Opening the second result")])
        #expect(ok["ok"]?.bool == true)
        #expect(await realTimeUntil { rig.said.count == 1 })
        #expect(rig.said == ["Opening the second result"])
        for text in ["Please enter your password here", "请告诉我你的验证码", "See [this](https://example.com)"] {
            let refused = await rig.call(LiveTools.say, ["text": .string(text)])
            #expect(refused["ok"]?.bool == false, "\(text)")
        }
        #expect(rig.said.count == 1)
    }

    @Test func checkAsksTheVerifierAboutTheNewestFrame() async {
        let checker = FakeChecker(0.83)
        let rig = LiveRig(checker: checker)
        await rig.show(F.searchEnglish)
        let frame = await rig.show(F.searchEnglish)
        let result = await rig.call(LiveTools.check, ["question": .string("Does the list show Jev?")])
        #expect(result["answer"]?.text == "yes")
        #expect(checker.framesSeen == [frame.seq])
        rig.probe.set { $0.secure = true }
        let secure = await rig.call(LiveTools.check, ["question": .string("Done?")])
        #expect(secure["ok"]?.bool == false)
        #expect(checker.framesSeen.count == 1)
    }

    @Test func aDelegatedTaskEndsWithANoteAndHoldsTheModelsOwnLines() async {
        let tasks = FakeTasks()
        let rig = LiveRig(tasks: tasks)
        await rig.show(F.searchEnglish)
        let started = await rig.call(LiveTools.task, ["op": .string("delegate"), "text": .string("tidy the desktop")])
        #expect(started["ok"]?.bool == true)
        #expect(tasks.delegated == ["tidy the desktop"])
        let busy = await rig.act(["click @\"Search button\""])
        #expect(busy["error"]?.text?.hasPrefix("busy") == true)
        #expect(await tasks.end(TaskOutcome(state: .done, summary: "Moved 12 files", failure: nil)))
        var notes = rig.toolbox.notes.makeAsyncIterator()
        let note = await notes.next()
        #expect(note?.contains("ended (done): Moved 12 files") == true)
        let after = await rig.act(["click @\"Search button\""])
        #expect(after["ok"]?.bool == true)
    }

    @Test func badArgumentsAndUnknownToolsAreAnsweredNotRun() async {
        let rig = LiveRig()
        let raw = await rig.toolbox.handle(ToolCall(id: "1", name: LiveTools.act, arguments: .object(["_raw": .string("{oops")])))
        #expect(raw["error"]?.text?.hasPrefix("bad arguments") == true)
        let numbers = await rig.call(LiveTools.act, ["lines": .array([.number(1)])])
        #expect(numbers["error"]?.text?.hasPrefix("bad arguments") == true)
        let unknown = await rig.call("shell", ["cmd": .string("ls")])
        #expect(unknown["error"]?.text?.hasPrefix("unknown tool") == true)
        #expect(rig.recording.calls.isEmpty)
    }

    @Test func theUsersOwnWordsReachTheGateNotTheModels() async {
        // A new site the user never named asks first (when the judge finds
        // it risky); one they named does not.
        let rig = LiveRig()
        await rig.show(F.searchEnglish)
        // The judge finds a site nobody named risky.
        rig.judge.state.withLock {
            $0.risk = { action in JudgeAnswer(score: action.contains("the user did not name") ? 0.9 : 0.1, kind: .other) }
        }
        async let asked = rig.act(["open \"https://unknown-site.example/x\""])
        let request = await rig.answer(.refuse)
        #expect(request != nil)
        _ = await asked
        await rig.toolbox.heard("open example.org please")
        let named = await rig.act(["open \"https://example.org\""])
        #expect(named["ok"]?.bool == true, "\(named)")
    }
}
