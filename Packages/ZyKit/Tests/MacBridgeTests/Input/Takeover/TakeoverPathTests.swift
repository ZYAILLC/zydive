import ApplicationServices
import CoreGraphics
import Foundation
import TestSupport
import Testing

@testable import AppCore
@testable import MacBridge

/// Takeover mode with fakes: the events it would post (recorded, never sent),
/// the windows on screen, the front app and the clock. Pixel x maps to
/// global x + 0.5 (`InputTesting.squareMapping`).
@Suite struct TakeoverPathTests {
    let pid = TakeoverRig.pid

    // MARK: - Drag, right click, chords

    @Test func aDragPressesAtTheStartMovesInStepsAndReleasesAtTheEndWithTheRealPointer() async {
        let rig = TakeoverRig()
        let r = await rig.run(.drag(x1: 100, y1: 100, x2: 300, y2: 200))
        #expect(r.ok && r.via == .takeover)
        #expect(rig.log.allSatisfy { $0.target == .system })
        let kinds = rig.events.map(\.kind)
        #expect(kinds.first == .mouseMove && kinds[1] == .mouseDown && kinds.last == .mouseUp)
        #expect(kinds.filter { $0 == .mouseDrag }.count == EventPlanner.dragSteps)
        let down = rig.events[1]
        let up = rig.events.last
        #expect(down.x == 100.5 && down.y == 100.5 && down.button == "left")
        #expect(up?.x == 300.5 && up?.y == 200.5)
        // The drag moves towards the end and never back.
        let xs = rig.events.filter { $0.kind == .mouseDrag }.compactMap(\.x)
        #expect(xs == xs.sorted() && xs.last == 300.5)
        #expect(rig.front.activations.isEmpty)
    }

    @Test func aRightClickPressesAndReleasesTheRightButtonAtThePoint() async {
        let rig = TakeoverRig()
        let r = await rig.run(.click(x: 40, y: 60, button: .right, count: 1))
        #expect(r.ok && r.via == .takeover)
        let presses = rig.events.filter { $0.kind == .mouseDown || $0.kind == .mouseUp }
        #expect(presses.map(\.kind) == [.mouseDown, .mouseUp])
        #expect(presses.allSatisfy { $0.button == "right" && $0.x == 40.5 && $0.y == 60.5 })
        #expect(rig.log.allSatisfy { $0.target == .system })
    }

    @Test func aChordGoesToTheTargetProcessWithItsModifiersHeldInOrder() async {
        let rig = TakeoverRig()
        let r = await rig.run(.press(keys: ["cmd", "shift", "z"]))
        #expect(r.ok && r.via == .takeover)
        #expect(rig.log.allSatisfy { $0.target == .process(pid) })
        #expect(rig.events.map(\.kind) == [.keyDown, .keyDown, .keyDown, .keyUp, .keyUp, .keyUp])
        #expect(rig.events.map { $0.key ?? "" } == ["cmd", "shift", "z", "z", "shift", "cmd"])
        let z = rig.events[2]
        #expect(z.flags & Keys.flags(for: ["cmd", "shift"]) == Keys.flags(for: ["cmd", "shift"]))
        // Nothing is held afterwards.
        #expect(await rig.backend.postedCount == 6)
    }

    @Test func aHeldModifierRidesOnTheRealClickAndIsLetGoInTheTargetProcess() async {
        let rig = TakeoverRig()
        #expect(await rig.run(.hold(key: "shift")).ok)
        #expect(await rig.run(.click(x: 10, y: 10, button: .left, count: 1)).ok)
        #expect(await rig.run(.release(key: "shift")).ok)
        let shift = Keys.flags(for: ["shift"])
        let mouse = rig.log.filter { $0.event.kind == .mouseDown || $0.event.kind == .mouseUp }
        #expect(mouse.count == 2 && mouse.allSatisfy { $0.target == .system && $0.event.flags & shift == shift })
        let keys = rig.log.filter { $0.event.isKey }
        #expect(keys.map(\.event.kind) == [.keyDown, .keyUp])
        #expect(keys.allSatisfy { $0.target == .process(pid) })
    }

    @Test func lockLogOutAndForceQuitAreRefusedWhateverIsSharedBeforeAnythingMoves() async {
        for stays in [true, false] {
            let rig = TakeoverRig(front: TakeoverRig.other, keysStayInApp: stays)
            for keys in [["control", "cmd", "q"], ["cmd", "shift", "q"], ["cmd", "option", "escape"]] {
                let r = await rig.run(.press(keys: keys))
                #expect(r.code == .denied, "\(keys)")
            }
            // Built up from held keys too.
            #expect(await rig.run(.hold(key: "control")).ok)
            #expect(await rig.run(.hold(key: "cmd")).ok)
            #expect(await rig.run(.press(keys: ["q"])).code == .denied)
            #expect(!rig.events.contains { $0.key == "q" })
        }
    }

    @Test func systemShortcutsAreRefusedWhileOneAppIsSharedAndGoToTheTargetWithTheWholeScreen() async {
        let one = TakeoverRig(keysStayInApp: true)
        for keys in [["cmd", "tab"], ["cmd", "space"], ["cmd", "shift", "3"]] {
            #expect(await one.run(.press(keys: keys)).code == .denied, "\(keys)")
        }
        #expect(one.poster.count == 0)
        let whole = TakeoverRig(keysStayInApp: false)
        #expect(await whole.run(.press(keys: ["cmd", "tab"])).ok)
        #expect(whole.log.count == 4 && whole.log.allSatisfy { $0.target == .process(pid) })
    }

    @Test func textIsNotTypedWhileCmdIsHeld() async {
        let rig = TakeoverRig()
        #expect(await rig.run(.hold(key: "cmd")).ok)
        let r = await rig.run(.type("abc"))
        #expect(r.code == .denied)
        #expect(!rig.events.contains { $0.kind == .unicode })
    }

    // MARK: - Covered target

    @Test func aPointUnderAnotherAppsWindowIsRefusedAndNothingIsSent() async {
        let cover = WindowInfo(id: 9, ownerPID: 4242, ownerName: "Other", bounds: CGRect(x: 0, y: 0, width: 200, height: 200))
        let rig = TakeoverRig(windows: [cover, TakeoverRig.window])
        let r = await rig.run(.click(x: 50, y: 50, button: .left, count: 1))
        #expect(r.code == .occluded && r.detail == "blocked by another app's window")
        // A drag that starts on the target but ends on the other window.
        let drag = await rig.run(.drag(x1: 600, y1: 600, x2: 100, y2: 100))
        #expect(drag.code == .occluded)
        // Scrolling there too.
        #expect(await rig.run(.scroll(x: 50, y: 50, dx: 0, dy: 120)).code == .occluded)
        #expect(rig.poster.count == 0)
        // Elsewhere on the target it goes through.
        #expect(await rig.run(.click(x: 600, y: 600, button: .left, count: 1)).ok)
    }

    @Test func thisAppsOwnWindowsBlockRealClicks() async {
        let own = WindowInfo(id: 3, ownerPID: getpid(), ownerName: "Island", bounds: CGRect(x: 400, y: 0, width: 200, height: 40))
        let rig = TakeoverRig(windows: [own, TakeoverRig.window])
        #expect(await rig.run(.click(x: 450, y: 10, button: .left, count: 1)).code == .occluded)
        #expect(rig.poster.count == 0)
    }

    @Test func aPointOutsideTheTargetsWindowsIsRefused() async {
        let small = WindowInfo(id: 7, ownerPID: TakeoverRig.pid, bounds: CGRect(x: 0, y: 0, width: 300, height: 300))
        let rig = TakeoverRig(windows: [small])
        let r = await rig.run(.click(x: 700, y: 700, button: .left, count: 1))
        #expect(r.code == .occluded && r.detail == "that point is not on a visible part of the target app's windows")
        // `hold mouse` presses where the real pointer is: checked there.
        rig.pointer.set(CGPoint(x: 900, y: 900))
        #expect(await rig.run(.holdMouse(.left)).code == .occluded)
        #expect(rig.poster.count == 0)
    }

    // MARK: - Front app

    @Test func aTargetBehindAnotherAppIsBroughtForwardOnceAndThenActedOn() async {
        let rig = TakeoverRig(front: TakeoverRig.other, comesForwardAfter: 0.2)
        let r = await rig.run(.click(x: 10, y: 10, button: .left, count: 1))
        #expect(r.ok && r.via == .takeover)
        #expect(rig.front.activations == [pid])
        #expect(rig.clock.now() >= 0.2 && rig.clock.now() <= 0.25)
        #expect(rig.events.contains { $0.kind == .mouseDown })
    }

    @Test func aTargetThatDoesNotComeForwardWithinHalfASecondIsNotActedOn() async {
        let rig = TakeoverRig(front: TakeoverRig.other, comesForwardAfter: nil)
        let r = await rig.run(.click(x: 10, y: 10, button: .left, count: 1))
        #expect(r.code == .targetNotFrontmost)
        #expect(rig.front.activations == [pid])
        #expect(rig.clock.now() >= 0.5 && rig.clock.now() < 0.55)
        #expect(rig.poster.count == 0)
        // Keys alike: nothing goes to a target that is not in front.
        #expect(await rig.run(.type("hi")).code == .targetNotFrontmost)
        #expect(rig.front.activations == [pid, pid] && rig.poster.count == 0)
    }

    @Test func aStopWhileWaitingForTheFrontSendsNothing() async {
        let rig = TakeoverRig(front: TakeoverRig.other, comesForwardAfter: nil)
        let stop = rig.stop
        rig.front.onActivate { stop.stop() }
        let r = await rig.run(.click(x: 10, y: 10, button: .left, count: 1))
        #expect(r.code == .cancelled && rig.poster.count == 0)
        #expect(rig.clock.now() < 0.5)
    }

    @Test func whenTheTargetLeavesTheFrontMidLineNothingMoreIsSentAndHeldKeysAreLetGo() async {
        // The user switches apps right after the first typed chunk.
        let rig = TakeoverRig(after: { n, front, _ in if n == 1 { front.switchTo(TakeoverRig.other) } })
        let text = String(repeating: "abcdefghij", count: 5)
        let r = await rig.run(.type(text))
        #expect(r.code == .targetNotFrontmost && r.via == .takeover)
        #expect(rig.events.filter { $0.kind == .unicode }.count == 1)
        #expect(rig.front.activations.isEmpty)

        let held = TakeoverRig(after: { n, front, _ in if n == 1 { front.switchTo(TakeoverRig.other) } })
        let chord = await held.run(.press(keys: ["shift", "a"]))
        #expect(chord.code == .targetNotFrontmost)
        #expect(held.events.map(\.kind) == [.keyDown, .keyUp])
        #expect(held.log.allSatisfy { $0.target == .process(pid) })
    }

    @Test func lettingGoNeverWaitsForTheFront() async {
        let rig = TakeoverRig()
        #expect(await rig.run(.hold(key: "shift")).ok)
        #expect(await rig.run(.move(x: 20, y: 20)).ok)
        #expect(await rig.run(.holdMouse(.left)).ok)
        rig.front.switchTo(TakeoverRig.other)
        #expect(await rig.run(.releaseMouse(.left)).ok)
        #expect(await rig.run(.release(key: "shift")).ok)
        #expect(rig.front.activations.isEmpty)
        #expect(rig.events.suffix(2).map(\.kind) == [.mouseUp, .keyUp])
    }

    // MARK: - Stop: let go where pressed

    @Test func aStopMidDragLetsTheButtonGoWhereItWentDown() async {
        // Stop after the move, the press and two drag steps.
        let rig = TakeoverRig(after: { n, _, stop in if n == 4 { stop.stop() } })
        let r = await rig.run(.drag(x1: 100, y1: 100, x2: 600, y2: 600))
        #expect(r.code == .cancelled)
        let afterStop = rig.events.dropFirst(4)
        #expect(afterStop.map(\.kind) == [.mouseUp])
        #expect(afterStop.first?.x == 100.5 && afterStop.first?.y == 100.5)
        #expect(!rig.events.contains { $0.kind == .mouseUp && $0.x == 600.5 })
        #expect(rig.log.allSatisfy { $0.target == .system })
    }

    @Test func aStopWhileTheButtonIsHeldLetsItGoWhereItWentDownNotWhereThePointerIs() async {
        let rig = TakeoverRig()
        #expect(await rig.run(.move(x: 100, y: 100)).ok)
        #expect(await rig.run(.holdMouse(.left)).ok)
        #expect(await rig.run(.move(x: 400, y: 300)).ok)
        #expect(rig.events.last?.kind == .mouseDrag)
        let before = rig.poster.count
        rig.backend.stop()
        await rig.backend.releaseAll()
        let after = rig.events.dropFirst(before)
        #expect(after.map(\.kind) == [.mouseUp])
        #expect(after.first?.x == 100.5 && after.first?.y == 100.5 && after.first?.button == "left")
    }

    @Test func holdMouseWithoutAPointPressesAtTheRealPointerAndIsLetGoThere() async {
        let rig = TakeoverRig(pointer: CGPoint(x: 250, y: 260))
        #expect(await rig.run(.hold(key: "option")).ok)
        #expect(await rig.run(.holdMouse(.left)).ok)
        let down = rig.events.last
        #expect(down?.kind == .mouseDown && down?.x == 250 && down?.y == 260)
        #expect(await rig.run(.move(x: 700, y: 700)).ok)
        rig.backend.stop()
        await rig.backend.releaseAll()
        let tail = rig.log.suffix(2)
        #expect(tail.map(\.event.kind) == [.mouseUp, .keyUp])
        #expect(tail.first?.event.x == 250 && tail.first?.event.y == 260 && tail.first?.target == .system)
        #expect(tail.last?.target == .process(pid))
    }

    /// A move reaches the real pointer a moment after it is sent: `hold
    /// mouse` right after it waits for the pointer, then presses there, not
    /// where the pointer was before the move.
    @Test func holdMouseRightAfterAMovePressesWhereTheMoveWent() async {
        let rig = TakeoverRig(pointer: CGPoint(x: 250, y: 260), pointerLag: 0.15)
        #expect(await rig.run(.move(x: 100, y: 100)).ok)
        #expect(rig.pointer.location == CGPoint(x: 250, y: 260), "the pointer has not caught up yet")
        #expect(await rig.run(.holdMouse(.left)).ok)
        let down = rig.events.last
        #expect(down?.kind == .mouseDown && down?.x == 100.5 && down?.y == 100.5)
    }

    /// If the pointer never gets to where the last move sent it, nothing is
    /// pressed.
    @Test func holdMouseIsNotPressedWhenThePointerNeverArrives() async {
        let rig = TakeoverRig(pointer: CGPoint(x: 250, y: 260))
        #expect(await rig.run(.move(x: 100, y: 100)).ok)
        rig.pointer.set(CGPoint(x: 600, y: 600))
        let before = rig.poster.count
        let r = await rig.run(.holdMouse(.left))
        #expect(r.code == .staleTarget)
        #expect(rig.poster.count == before, "nothing was sent")
    }

    @Test func keysHeldForAnotherTargetAreLetGoFirst() async {
        let rig = TakeoverRig()
        #expect(await rig.run(.hold(key: "shift")).ok)
        let other = TargetProcess(pid: 999_003, startedAt: Date(timeIntervalSince1970: 1_800_000_100), bundleID: nil)
        let r = await rig.run(.click(x: 10, y: 10, button: .left, count: 1), target: other)
        #expect(r.code == .staleTarget)
        #expect(rig.log.last?.event.kind == .keyUp && rig.log.last?.target == .process(pid))
        #expect(!rig.events.contains { $0.kind == .mouseDown })
    }

    // MARK: - Accessibility first for #N and typing

    func tree() -> (app: FakeApp, button: FakeInputNode, field: FakeInputNode, label: FakeInputNode) {
        let app = FakeApp()
        let window = app.window(CGRect(x: 0, y: 0, width: 600, height: 600))
        let button = window.add(.button("send", CGRect(x: 100, y: 100, width: 80, height: 30)))
        let field = window.add(.textField("to", CGRect(x: 200, y: 100, width: 200, height: 24)))
        let label = window.add(FakeInputNode("AXStaticText", frame: CGRect(x: 100, y: 200, width: 100, height: 20)))
        label.identifier = "hint"
        return (app, button, field, label)
    }

    let table = ElementTable(
        id: "t1", frameSeq: 1,
        items: [
            1: UIElementInfo(id: 1, role: "AXButton", title: "send", identifier: "send", rect: PixelRect(x: 100, y: 100, width: 80, height: 30)),
            2: UIElementInfo(id: 2, role: "AXTextField", identifier: "to", rect: PixelRect(x: 200, y: 100, width: 200, height: 24)),
            3: UIElementInfo(id: 3, role: "AXStaticText", identifier: "hint", rect: PixelRect(x: 100, y: 200, width: 100, height: 20)),
        ], truncated: false, width: 1000, height: 1000)

    func ref(_ n: Int) -> AppCore.ElementRef { AppCore.ElementRef(number: n, table: "t1") }

    @Test func elementLinesAndTypingUseAccessibilityBeforeTheRealPointer() async {
        let t = tree()
        let rig = TakeoverRig(front: TakeoverRig.other, comesForwardAfter: nil, app: t.app)
        #expect(await rig.run(.pressElement(ref(1)), table: table).via == .accessibility)
        #expect(await rig.run(.typeElement(ref(2), text: "张伟"), table: table).via == .accessibility)
        #expect(t.field.text == "张伟")
        // Nothing needed the front or the pointer.
        #expect(rig.poster.count == 0 && rig.front.activations.isEmpty)
    }

    @Test func anElementWithoutAnActionIsClickedAtItsCentreWithTheRealPointer() async {
        let t = tree()
        let rig = TakeoverRig(app: t.app)
        let r = await rig.run(.pressElement(ref(3)), table: table)
        #expect(r.ok && r.via == .takeover)
        let down = rig.events.first { $0.kind == .mouseDown }
        #expect(down?.x == 150.5 && down?.y == 210.5)
        #expect(rig.log.allSatisfy { $0.target == .system })
        let only = await rig.run(.pressElement(ref(3)), table: table, axOnly: true)
        #expect(only.code == .accessibilityFailed && rig.poster.count == 3)
    }

    @Test func typingWithoutAnAccessibleFieldSendsCharactersToTheTargetProcess() async {
        let rig = TakeoverRig()
        let r = await rig.run(.type("你好 Jev"))
        #expect(r.ok && r.via == .takeover)
        #expect(rig.events.map(\.kind) == [.unicode])
        #expect(rig.events.first?.text == "你好 Jev")
        #expect(rig.log.first?.target == .process(pid))
    }

    @Test func coordinateClicksDoNotGoThroughAccessibility() async {
        let t = tree()
        let rig = TakeoverRig(app: t.app)
        let r = await rig.run(.click(x: 120, y: 110, button: .left, count: 1))
        #expect(r.via == .takeover)
        #expect(t.app.actionsDone.isEmpty)
    }

    // MARK: - Background mode on the same backend

    @Test func backgroundModeIsUnchangedOnTheTakeoverBackend() async {
        let rig = TakeoverRig(front: TakeoverRig.other, comesForwardAfter: nil)
        #expect(await rig.run(.click(x: 10, y: 10, button: .left, count: 1), mode: .background).ok)
        #expect(await rig.run(.press(keys: ["cmd", "z"]), mode: .background).ok)
        #expect(rig.log.allSatisfy { $0.target == .process(pid) })
        #expect(rig.front.activations.isEmpty)
    }
}

@Suite struct KeyRoutingPosterTests {
    @Test func keysForTheSystemGoToTheNamedProcessAndPointerEventsPassThrough() throws {
        let base = RecordingPoster()
        let keys = KeyRoutingPoster(base: base)
        // No target yet: a key is refused, a release has nothing to let go.
        #expect(throws: PostError.self) { try keys.post(OSEvent(.keyDown, key: "a"), to: .system) }
        try keys.post(OSEvent(.keyUp, key: "a"), to: .system)
        #expect(base.count == 0)
        keys.route(keysTo: 4321)
        try keys.post(OSEvent(.keyDown, key: "a"), to: .system)
        try keys.post(OSEvent(.unicode, text: "x"), to: .system)
        try keys.post(OSEvent(.mouseDown, x: 1, y: 2), to: .system)
        try keys.post(OSEvent(.keyDown, key: "b"), to: .process(77))
        #expect(base.log.map(\.target) == [.process(4321), .process(4321), .system, .process(77)])
    }

    @Test func keysAreNeverRoutedToThisAppsOwnProcess() {
        let keys = KeyRoutingPoster(base: RecordingPoster())
        keys.route(keysTo: getpid())
        #expect(throws: PostError.ownProcess) { try keys.post(OSEvent(.keyDown, key: "a"), to: .system) }
    }
}
