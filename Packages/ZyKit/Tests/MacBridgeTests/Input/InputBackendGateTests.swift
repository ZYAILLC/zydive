import CoreGraphics
import Foundation
import TestSupport
import Testing

@testable import AppCore
@testable import MacBridge

/// What must hold before anything is sent: a valid permit, a mode that acts,
/// no stop, a live target that is not this process. Recording poster only.
@Suite struct InputBackendGateTests {
    let click = Command.click(x: 100, y: 100, button: .left, count: 1)

    @Test func aPermittedClickGoesOnlyToTheTargetProcess() async {
        let (backend, poster) = InputTesting.backend()
        let result = await InputTesting.run(backend, click)
        #expect(result.ok && result.via == .events)
        #expect(poster.log.map(\.event.kind) == [.mouseMove, .mouseDown, .mouseUp])
        #expect(poster.log.allSatisfy { $0.target == .process(InputTesting.fakeTarget.pid) })
        #expect(poster.log[1].event.x == 100.5 && poster.log[1].event.y == 100.5)
    }

    @Test func withoutAValidPermitNothingIsSent() async throws {
        let (backend, poster) = InputTesting.backend()
        let target = InputTesting.fakeTarget

        // A permit already used.
        let (line, permit) = InputTesting.permitted(click)
        #expect(await backend.perform(line, permit: permit, target: target, frame: InputTesting.frame(), table: nil, mode: .background, axOnly: false).ok)
        let sent = poster.count
        let again = await backend.perform(line, permit: permit, target: target, frame: InputTesting.frame(), table: nil, mode: .background, axOnly: false)
        #expect(again.code == .permitRejected)

        // A permit for another line with the same text.
        let (_, otherPermit) = InputTesting.permitted(click)
        let twin = ParsedLine(command: click, canonical: line.canonical, asWritten: line.canonical, index: 0)
        #expect(await backend.perform(twin, permit: otherPermit, target: target, frame: InputTesting.frame(), table: nil, mode: .background, axOnly: false).code == .permitRejected)

        // A permit for another process.
        let (l3, p3) = InputTesting.permitted(click)
        let other = TargetProcess(pid: target.pid, startedAt: target.startedAt.addingTimeInterval(1), bundleID: target.bundleID)
        #expect(await backend.perform(l3, permit: p3, target: other, frame: InputTesting.frame(), table: nil, mode: .background, axOnly: false).code == .permitRejected)

        // A permit for background presented for takeover.
        let (l4, p4) = InputTesting.permitted(click)
        #expect(await backend.perform(l4, permit: p4, target: target, frame: InputTesting.frame(), table: nil, mode: .takeover, axOnly: false).code == .permitRejected)

        #expect(poster.count == sent)
    }

    @Test(arguments: [RunMode.guide, .dryRun])
    func explainAndDryRunNeverAct(mode: RunMode) async {
        let (backend, poster) = InputTesting.backend()
        for command in [click, .type("hello"), .press(keys: ["return"]), .scroll(x: 10, y: 10, dx: 0, dy: 80)] {
            let result = await InputTesting.run(backend, command, mode: mode)
            #expect(result.code == .modeForbidsInput && !result.ok)
        }
        #expect(poster.count == 0)
        #expect(await backend.postedCount == 0)
    }

    @Test func neverActsOnItsOwnProcess() async throws {
        let (backend, poster) = InputTesting.backend()
        let me = try #require(ProcessLookup.target(pid: getpid()))
        let result = await InputTesting.run(backend, click, target: me)
        #expect(result.code == .unsupported && poster.count == 0)
        // The poster refuses it too, whatever calls it.
        #expect(throws: PostError.ownProcess) { try poster.post(OSEvent(.keyDown, key: "a"), to: .process(getpid())) }
        let real = CGEventPoster(stop: InputStopSignal(), layout: KeyboardLayout(table: [:]), windows: { [] })
        #expect(throws: PostError.ownProcess) { try real.post(OSEvent(.keyDown, key: "a"), to: .process(getpid())) }
    }

    @Test func aTargetThatQuitIsNotActedOn() async {
        let (backend, poster) = InputTesting.backend(alive: false)
        #expect(await InputTesting.run(backend, click).code == .targetGone)
        #expect(poster.count == 0)
    }

    @Test func aStopBeforeTheCommandSendsNothingUntilReset() async {
        let (backend, poster) = InputTesting.backend()
        backend.stop()
        #expect(await InputTesting.run(backend, click).code == .cancelled)
        #expect(await InputTesting.run(backend, .type("abc")).code == .cancelled)
        #expect(poster.count == 0)
        backend.resetStop()
        #expect(await InputTesting.run(backend, click).ok)
        #expect(poster.count == 3)
    }

    @Test func aStopMidwaySendsNoFurtherEventAndLetsGoOfTheButton() async {
        let stop = InputStopSignal()
        // Stop right after the button went down (event 2 of the drag).
        let (backend, poster) = InputTesting.backend(stop: stop, after: { n in if n == 2 { stop.stop() } })
        let result = await InputTesting.run(backend, .drag(x1: 100, y1: 100, x2: 300, y2: 300))
        #expect(result.code == .cancelled)
        let kinds = poster.log.map(\.event.kind)
        #expect(kinds.prefix(2) == [.mouseMove, .mouseDown])
        // After the stop only the release went out.
        #expect(Array(kinds.dropFirst(2)) == [.mouseUp])
        #expect(!kinds.contains(.mouseDrag))
        await backend.releaseAll()
        #expect(poster.count == 3)
    }

    @Test func aWaitEndsEarlyOnStop() async {
        let clock = ManualClock()
        let (backend, _) = InputTesting.backend(clock: clock)
        let waiting = Task { await InputTesting.run(backend, .wait(milliseconds: 10_000)) }
        #expect(await clock.waitForSleepers(1))
        clock.advance(by: 0.05)
        #expect(await clock.waitForSleepers(1))
        backend.stop()
        clock.advance(by: 0.05)
        let result = await waiting.value
        #expect(result.code == .cancelled)
    }

    @Test func aWaitTakesItsTimeOnTheSessionClock() async {
        let clock = ManualClock()
        let (backend, _) = InputTesting.backend(clock: clock)
        let waiting = Task { await InputTesting.run(backend, .wait(milliseconds: 200)) }
        for _ in 0..<4 {
            #expect(await clock.waitForSleepers(1))
            clock.advance(by: 0.05)
        }
        let result = await waiting.value
        #expect(result.ok && result.via == .none)
        #expect(clock.now() >= 0.2)
    }

    @Test func feedbackAndDrawingLinesSendNothing() async {
        let (backend, poster) = InputTesting.backend()
        for command in [Command.say("hi"), .note("n"), .done("ok"), .pointAt(x: 1, y: 1, label: "here"), .clearDrawings] {
            let result = await InputTesting.run(backend, command)
            #expect(result.ok && result.via == .none)
        }
        #expect(poster.count == 0)
    }
}

/// System chords: refused before anything is sent, whatever was held.
@Suite struct SystemChordTests {
    @Test func sessionChordsAreRefusedInEveryMode() {
        for keys in [["control", "cmd", "q"], ["cmd", "shift", "q"], ["cmd", "option", "escape"], ["rightcmd", "option", "shift", "escape"]] {
            #expect(SystemChords.refusal(keys, appOnly: false) == .session)
            #expect(SystemChords.refusal(keys, appOnly: true) == .session)
        }
        #expect(SystemChords.refusal(["fn", "control", "cmd", "q"], appOnly: false) == .session)
    }

    @Test func appOnlyChordsAreRefusedOnlyWhereKeysStayInTheApp() {
        for keys in [["cmd", "space"], ["cmd", "tab"], ["cmd", "shift", "4"], ["control", "f2"], ["cmd", "option", "d"]] {
            #expect(SystemChords.refusal(keys, appOnly: true) == .appOnly)
            #expect(SystemChords.refusal(keys, appOnly: false) == nil)
        }
        for keys in [["cmd", "c"], ["cmd", "shift", "t"], ["return"], ["cmd", "a"]] {
            #expect(SystemChords.refusal(keys, appOnly: true) == nil)
        }
    }

    @Test func backgroundRefusesChordsBuiltFromHeldKeys() async {
        let (backend, poster) = InputTesting.backend()
        #expect(await InputTesting.run(backend, .press(keys: ["control", "cmd", "q"])).code == .denied)
        #expect(await InputTesting.run(backend, .press(keys: ["cmd", "tab"])).code == .denied)
        #expect(poster.count == 0)
        // cmd held by an earlier line, then shift+q.
        #expect(await InputTesting.run(backend, .hold(key: "cmd")).ok)
        #expect(await InputTesting.run(backend, .press(keys: ["shift", "q"])).code == .denied)
        // Text while cmd is held would run shortcuts.
        #expect(await InputTesting.run(backend, .type("q")).code == .denied)
        let sentKeys = poster.log.map(\.event).filter { $0.kind == .keyDown }.compactMap(\.key)
        #expect(sentKeys == ["cmd"])
        await backend.releaseAll()
        #expect(poster.log.last?.event.kind == .keyUp && poster.log.last?.event.key == "cmd")
    }

    @Test func keysAndTextGoToTheTargetProcessAsUnicode() async {
        let (backend, poster) = InputTesting.backend()
        #expect(await InputTesting.run(backend, .type("你好，世界 and more text than one chunk")).ok)
        let chunks = poster.log.filter { $0.event.kind == .unicode }
        #expect(chunks.map { $0.event.text ?? "" }.joined() == "你好，世界 and more text than one chunk")
        #expect(chunks.allSatisfy { $0.target == .process(InputTesting.fakeTarget.pid) && $0.event.keyCode == nil })
        #expect(chunks.count == 2)
    }
}

/// Whether the point is on a visible part of the target, as the model saw it.
@Suite struct OcclusionTests {
    let target = InputTesting.fakeTarget.pid

    func windows() -> [WindowInfo] {
        [
            // Front to back: another app's small window over the target's.
            WindowInfo(id: 2, ownerPID: 4242, ownerName: "Other", bounds: CGRect(x: 100, y: 100, width: 100, height: 100)),
            WindowInfo(id: 3, ownerPID: getpid(), ownerName: "Us", layer: 25, bounds: CGRect(x: 0, y: 0, width: 1000, height: 40)),
            WindowInfo(id: 1, ownerPID: InputTesting.fakeTarget.pid, bounds: CGRect(x: 0, y: 0, width: 500, height: 500)),
        ]
    }

    @Test func aCoveredPointIsRefusedBeforeAnythingIsSent() async {
        let (backend, poster) = InputTesting.backend(windows: windows())
        let covered = await InputTesting.run(backend, .click(x: 150, y: 150, button: .left, count: 1))
        #expect(covered.code == .occluded && covered.detail?.contains("another app") == true)
        let outside = await InputTesting.run(backend, .scroll(x: 700, y: 700, dx: 0, dy: 40))
        #expect(outside.code == .occluded)
        #expect(poster.count == 0)
    }

    @Test func ownWindowsDoNotBlockInputSentToTheProcess() async {
        // The island is never in the screenshot and posted input passes it.
        let (backend, poster) = InputTesting.backend(windows: windows())
        #expect(await InputTesting.run(backend, .click(x: 20, y: 20, button: .left, count: 1)).ok)
        #expect(await InputTesting.run(backend, .click(x: 300, y: 300, button: .left, count: 1)).ok)
        #expect(poster.count == 6)
    }

    @Test func theDockCountsOnlyWhereItsItemsAre() {
        let dock: pid_t = 77
        let screen = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let list = [
            WindowInfo(id: 5, ownerPID: dock, ownerName: "Dock", layer: 20, bounds: screen),
            WindowInfo(id: 1, ownerPID: target, bounds: CGRect(x: 0, y: 0, width: 1728, height: 1117)),
        ]
        let strip = CGRect(x: 400, y: 1020, width: 930, height: 84)
        let replaced = WindowStack.replacingDockWindows(list, dockPID: dock, regions: [strip])
        let stack = WindowStack.clickStack(replaced, target: target, own: getpid(), ownBlocks: false)
        #expect(stack.first { $0.contains(800, 500) }?.isTarget == true)
        #expect(stack.first { $0.contains(800, 1050) }?.isTarget == false)
        // When the Dock cannot be read (or shows Mission Control), it blocks.
        let unread = WindowStack.clickStack(
            WindowStack.replacingDockWindows(list, dockPID: dock, regions: nil), target: target, own: getpid(), ownBlocks: false)
        #expect(unread.first { $0.contains(800, 500) }?.isTarget == false)
    }

    @Test func clickStackKeepsOwnWindowsOnlyWhenTheyBlock() {
        let list = windows() + [WindowInfo(id: 9, ownerPID: 5, alpha: 0, bounds: CGRect(x: 0, y: 0, width: 10, height: 10))]
        let background = WindowStack.clickStack(list, target: target, own: getpid(), ownBlocks: false)
        #expect(background.count == 2 && background.last?.isTarget == true)
        let takeover = WindowStack.clickStack(list, target: target, own: getpid(), ownBlocks: true)
        #expect(takeover.count == 3)
        #expect(WindowStack.placement(of: target, at: CGPoint(x: 150, y: 150), in: list)?.id == 1)
        #expect(WindowStack.placement(of: target, at: CGPoint(x: 600, y: 150), in: list) == nil)
    }

    /// The pointer the window server draws as a window while the screen is
    /// recorded never counts as covering a point; a window of the user's own
    /// apps, or of root, at that level still does, and so does any other
    /// level.
    @Test func onlyTheWindowServersPointerLevelWindowsAreLeftOut() {
        let level = WindowStack.cursorLevel
        let me: uid_t = 501
        #expect(WindowStack.isPointerOverlay(layer: level, ownerUID: { 88 }, me: me))
        #expect(!WindowStack.isPointerOverlay(layer: level, ownerUID: { me }, me: me))
        #expect(!WindowStack.isPointerOverlay(layer: level, ownerUID: { 0 }, me: me))
        #expect(!WindowStack.isPointerOverlay(layer: level, ownerUID: { nil }, me: me))
        #expect(!WindowStack.isPointerOverlay(layer: 24, ownerUID: { 88 }, me: me), "the menu bar still covers")
        #expect(!WindowStack.isPointerOverlay(layer: level - 1, ownerUID: { 88 }, me: me))
    }
}
