// Portions derived from Freefall (MIT). See NOTICE.
import Foundation
import Testing

@testable import AppCore

@Suite struct KeysTests {
    @Test func namesAliasesAndCombos() {
        #expect(Keys.normalize(" Ctrl ") == "control")
        #expect(Keys.normalize("⌘") == "cmd")
        #expect(Keys.normalize("\u{212A}") == "k")  // Kelvin sign lowers to k, as in Python
        #expect(Keys.normalize("delete") == "delete")  // the Mac reading: backspace
        #expect(Keys.normalize("nope") == nil)
        #expect(Keys.parseCombo("+") == nil)
        #expect(Keys.parseCombo("plus") == ["+"])
        #expect(Keys.parseCombo("cmd++") == ["cmd", "+"])
        #expect(Keys.parseCombo("cmd+plus") == ["cmd", "+"])
        #expect(Keys.parseCombo("cmd+nope") == nil)
        #expect(Keys.parseCombo("cmd + shift + t") == ["cmd", "shift", "t"])
        #expect(Keys.flags(for: ["cmd", "shift"]) == 0x0012_0000)
        #expect(Keys.flags(for: ["rightcmd", "t"]) == 0x0010_0000)
        #expect(Keys.code("return") == 36)
        #expect(Keys.code("\u{37E}") == nil)
    }
}

@Suite struct MappingAndPlanTests {
    let main = DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 1512, heightPt: 982, scale: 2)

    func identity(_ w: Int, _ h: Int) -> Mapping {
        Mapping(shotW: w, shotH: h, display: DisplayGeometry(id: 1, x: 0, y: 0, widthPt: Double(w), heightPt: Double(h), scale: 1))
    }

    @Test func frameSizeCapsLongEdge() {
        let (w, h) = Mapping.frameSize(widthPt: 1512, heightPt: 982, scale: 2)
        #expect(w == 1280 && h == 831)
        let (w2, h2) = Mapping.frameSize(widthPt: 800, heightPt: 600, scale: 1)
        #expect(w2 == 800 && h2 == 600)
    }

    @Test func toGlobalAndBack() {
        let m = Mapping(shotW: 1280, shotH: 831, display: main)
        let p = m.toGlobal(640, 415)
        #expect(abs(p.x - 756.6) < 0.2 && abs(p.y - 491.0) < 0.6)
        let s = m.toShot(p.x, p.y)
        #expect(s?.x == 640 && s?.y == 415)
        let c = m.toGlobal(-50, 99999)  // clamped to the screenshot
        #expect(c.x > 0 && c.y < 982)
    }

    @Test func roundingIsPythonsRoundToOneDecimal() {
        #expect(Mapping.round1(0.25) == 0.2)
        #expect(Mapping.round1(0.35) == 0.3)  // 0.35 is just below .35 in binary
        #expect(Mapping.round1(2.675) == 2.7)
        #expect(Mapping.round1(-0.04) == 0 && Mapping.round1(-0.04).sign == .minus)
    }

    @Test func secondaryDisplayWithNegativeOrigin() {
        let left = DisplayGeometry(id: 2, x: -1440, y: 0, widthPt: 1440, heightPt: 900, scale: 2)
        let m = Mapping(shotW: 1440, shotH: 900, display: left)
        #expect(m.toGlobal(0, 0) == (-1439.5, 0.5))
        #expect(m.toGlobal(5000, -3) == (-0.5, 0.5))
        #expect(m.toShot(-1439.5, 0.5)! == (0, 0))
        #expect(m.toShot(10, 0.5) == nil)  // on the main display
    }

    @Test func planClickAndDouble() throws {
        var held = HeldState()
        let m = identity(1512, 982)
        let evs = try EventPlanner.plan(.click(x: 10, y: 20, button: .left, count: 1), mapping: m, held: &held)
        #expect(evs.map(\.kind) == [.mouseMove, .mouseDown, .mouseUp])
        #expect(evs[1].x == 10.5)
        let dbl = try EventPlanner.plan(.double(x: 10, y: 20), mapping: m, held: &held)
        #expect(dbl.filter { $0.kind == .mouseDown }.map(\.clickState) == [1, 2])
        #expect(throws: EventPlanner.PlanError.noMapping) {
            try EventPlanner.plan(.move(x: 1, y: 1), mapping: nil, held: &held)
        }
    }

    @Test func planPressWithHeldModifier() throws {
        var held = HeldState()
        _ = try EventPlanner.plan(.hold(key: "shift"), mapping: nil, held: &held)
        #expect(held.flags == 0x0002_0000)
        let evs = try EventPlanner.plan(.press(keys: ["cmd", "t"]), mapping: nil, held: &held)
        #expect(evs.map(\.describe) == [
            "key_down(cmd=0x37) flags=0x120000",
            "key_down(t=0x11) flags=0x120000",
            "key_up(t=0x11) flags=0x120000",
            "key_up(cmd=0x37) flags=0x20000",
        ])
    }

    @Test func holdMouseMakesMoveADrag() throws {
        var held = HeldState()
        let m = identity(100, 100)
        _ = try EventPlanner.plan(.holdMouse(.left), mapping: m, held: &held)
        let mv = try EventPlanner.plan(.move(x: 50, y: 50), mapping: m, held: &held)
        #expect(mv.first?.kind == .mouseDrag)
        _ = try EventPlanner.plan(.hold(key: "cmd"), mapping: nil, held: &held)
        #expect(held.names == ["cmd", "mouse_left"])
        let rel = try EventPlanner.releaseAll(&held)
        #expect(rel.map(\.kind) == [.mouseUp, .keyUp])
        #expect(held.isEmpty)
    }

    @Test func releaseAllAtThePressPointDragsBackThenLetsGoThere() throws {
        var held = HeldState(keys: ["shift"], button: "left")
        let rel = try EventPlanner.releaseAll(&held, at: (x: 10, y: 72))
        #expect(rel.map(\.kind) == [.mouseDrag, .mouseUp, .keyUp])
        #expect(rel[0].x == 10 && rel[0].y == 72 && rel[1].x == 10 && rel[1].y == 72)
        #expect(held.isEmpty)
    }

    @Test func typeChunksAt20UTF16UnitsWithoutSplittingACharacter() throws {
        var held = HeldState()
        let evs = try EventPlanner.plan(Command.type(String(repeating: "a", count: 45)), mapping: nil, held: &held)
        #expect(evs.map { $0.text?.count ?? 0 } == [20, 20, 5])
        // Emoji are 2 UTF-16 units and are never split.
        let e = try EventPlanner.plan(Command.type(String(repeating: "\u{1F600}", count: 11)), mapping: nil, held: &held)
        #expect(e.map { $0.text?.utf16.count ?? 0 } == [20, 2])
        // A letter with a combining accent stays in one event.
        let accents = try EventPlanner.plan(Command.type(String(repeating: "a", count: 19) + "e\u{301}x"), mapping: nil, held: &held)
        #expect(accents.map { $0.text ?? "" } == [String(repeating: "a", count: 19), "e\u{301}x"])
    }

    @Test func scrollDirection() throws {
        var held = HeldState()
        let m = identity(100, 100)
        let evs = try EventPlanner.plan(.scroll(x: 5, y: 5, dx: 0, dy: 120), mapping: m, held: &held)
        #expect(evs[1].dy == -3)
        let small = try EventPlanner.plan(.scroll(x: 5, y: 5, dx: 0, dy: -5), mapping: m, held: &held)
        #expect(small[1].dy == 1)
        let half = try EventPlanner.plan(.scroll(x: 5, y: 5, dx: 0, dy: 20), mapping: m, held: &held)
        #expect(half[1].dy == -1)  // -round(0.5) is 0: at least one line
    }

    @Test func commandsWithoutInputPlanNothing() throws {
        var held = HeldState()
        for c: Command in [.say("hi"), .open("Safari"), .inspect(x: 1, y: 1, width: 5, height: 5), .clearDrawings,
                           .pressElement(ElementRef(number: 1, table: "t")), .ask(question: "q", options: [])]
        {
            #expect(try EventPlanner.plan(c, mapping: nil, held: &held).isEmpty)
        }
    }
}

@Suite struct CapturePlanTests {
    let scopeApp = ShareScope.app(bundleID: "com.example.fixture")

    @Test func sharingADisplayCapturesTheWholeDisplay() {
        #expect(CaptureSource.choose(scope: .display(id: nil), appCapturable: false) == .display)
        #expect(CaptureSource.choose(scope: .display(id: 1), appCapturable: true) == .display)
        #expect(!CaptureSource.guardsFrames(.display(id: nil)))
        #expect(!CaptureSource.restrictsClicks(.display(id: nil)))
    }

    /// The privacy rule: an app that cannot be captured never turns into a
    /// whole-display capture.
    @Test func sharingAnAppFailsClosed() {
        #expect(CaptureSource.choose(scope: scopeApp, appCapturable: true) == .targetApp)
        #expect(CaptureSource.choose(scope: scopeApp, appCapturable: false) == .refuse)
        #expect(CaptureSource.guardsFrames(scopeApp) && CaptureSource.restrictsClicks(scopeApp))
    }

    @Test func maskKeepsOnlyTheTargetWindowsOnThisDisplay() {
        let d = DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 1512, heightPt: 982, scale: 2)
        let m = Mapping(shotW: 1280, shotH: 831, display: d)
        let rects = CaptureSource.maskRects(windows: [
            .init(x: 1052, y: 570, w: 420, h: 372),  // bottom right
            .init(x: 1400, y: 900, w: 300, h: 300),  // partly off this display: clipped
            .init(x: -1600, y: 0, w: 800, h: 600),  // on a display to the left: dropped
        ], mapping: m)
        #expect(rects.count == 2)
        #expect(rects[0].x == 890 && rects[0].y == 482)
        #expect(rects[0].maxX <= 1280 && rects[0].maxY <= 831)
        #expect(rects[1].maxX == 1280 && rects[1].maxY == 831)
        #expect(CaptureSource.maskRects(windows: [], mapping: m).isEmpty)
    }

    @Test func capturableMatchesThePidNotTheName() {
        let target: Int32 = 501
        let stray = [CaptureSource.Window(pid: 777, onScreen: true, layer: 0)]
        #expect(!CaptureSource.capturable(pid: target, windows: stray))
        let offSpace = stray + [CaptureSource.Window(pid: target, onScreen: false, layer: 0)]
        #expect(!CaptureSource.capturable(pid: target, windows: offSpace))
        let overlay = [CaptureSource.Window(pid: target, onScreen: true, layer: 25)]
        #expect(!CaptureSource.capturable(pid: target, windows: overlay))
        let ok = offSpace + overlay + [CaptureSource.Window(pid: target, onScreen: true, layer: 0)]
        #expect(CaptureSource.capturable(pid: target, windows: ok))
    }

    @Test func captureStopsWhenTheBoundProcessExitsOrItsPidIsReused() {
        let bound = TargetProcess(pid: 4242, startedAt: Date(timeIntervalSince1970: 1_700_000_000), bundleID: "a")
        #expect(CaptureSource.stillBound(bound, current: bound))
        #expect(!CaptureSource.stillBound(bound, current: nil))
        let reused = TargetProcess(pid: 4242, startedAt: Date(timeIntervalSince1970: 1_700_000_900), bundleID: "a")
        #expect(!CaptureSource.stillBound(bound, current: reused))
    }

    @Test func cropRegionIsTheMaskedWindowsPlusPadding() {
        let d = DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 1512, heightPt: 982, scale: 2)
        #expect(CaptureSource.cropRegion(windows: [.init(x: 1052, y: 670, w: 420, h: 272)], display: d)
            == DisplayGeometry(id: 1, x: 1044, y: 662, widthPt: 436, heightPt: 288, scale: 2))
        #expect(CaptureSource.cropRegion(windows: [.init(x: 1300, y: 900, w: 400, h: 200)], display: d)
            == DisplayGeometry(id: 1, x: 1292, y: 892, widthPt: 220, heightPt: 90, scale: 2))
        let two = CaptureSource.cropRegion(
            windows: [.init(x: 100, y: 100, w: 200, h: 100), .init(x: 400, y: 300, w: 100, h: 100), .init(x: 0, y: 0, w: 4, h: 4)],
            display: d)
        #expect(two == DisplayGeometry(id: 1, x: 92, y: 92, widthPt: 416, heightPt: 316, scale: 2))
        #expect(CaptureSource.cropRegion(windows: [], display: d) == nil)
        #expect(CaptureSource.cropRegion(windows: [.init(x: 5000, y: 5000, w: 300, h: 300)], display: d) == nil)
    }

    @Test func offWindowFindsGapAndPaddingPoints() throws {
        let wins: [CaptureSource.Rect] = [.init(x: 100, y: 100, w: 200, h: 100), .init(x: 400, y: 100, w: 100, h: 100)]
        var held = HeldState()
        let identity = Mapping(shotW: 1000, shotH: 1000, display: DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 1000, heightPt: 1000, scale: 1))
        func off(_ cmd: Command, pointer: (x: Double, y: Double) = (150, 150)) throws -> (x: Double, y: Double)? {
            CaptureSource.offWindow(try EventPlanner.plan(cmd, mapping: identity, held: &held), windows: wins, pointer: pointer)
        }
        #expect(try off(.click(x: 150, y: 150, button: .left, count: 1)) == nil)
        #expect(try off(.click(x: 450, y: 199, button: .right, count: 2)) == nil)
        #expect(try off(.click(x: 350, y: 150, button: .left, count: 1))! == (350.5, 150.5))  // the gap
        #expect(try off(.click(x: 96, y: 150, button: .left, count: 1))! == (96.5, 150.5))  // left padding
        #expect(try off(.click(x: 300, y: 150, button: .left, count: 1))! == (300.5, 150.5))  // right edge is outside
        #expect(try off(.double(x: 150, y: 204)) != nil)
        #expect(try off(.scroll(x: 350, y: 150, dx: 0, dy: 120)) != nil)
        #expect(try off(.drag(x1: 150, y1: 150, x2: 450, y2: 150)) == nil)
        #expect(try off(.drag(x1: 150, y1: 150, x2: 350, y2: 150))! == (350.5, 150.5))
        #expect(try off(.move(x: 350, y: 150)) == nil)  // hovering presses nothing
        held = HeldState()
        #expect(try off(.holdMouse(.left), pointer: (350, 150)) != nil)  // a press without a point: at the pointer
        held = HeldState()
        #expect(try off(.holdMouse(.left), pointer: (450, 150)) == nil)
        #expect(try off(.releaseMouse(.left), pointer: (350, 150)) == nil)  // letting go is never refused
    }

    @Test func offTargetRefusesPointsCoveredByAnotherApp() {
        let target = StackedWindow(x: 100, y: 100, w: 400, h: 300, isTarget: true)
        let onTop = StackedWindow(x: 200, y: 150, w: 100, h: 100, isTarget: false, owner: "Other")
        let behind = StackedWindow(x: 0, y: 0, w: 1000, h: 1000, isTarget: false)
        let stack = [onTop, target, behind]
        func off(_ x: Double, _ y: Double, _ s: [StackedWindow], kind: OSEvent.Kind = .mouseDown) -> StackedWindow?? {
            CaptureSource.offTarget([OSEvent(kind, x: x, y: y)], stack: s, pointer: (0, 0)).map(\.blocker)
        }
        #expect(off(250, 200, stack) == .some(onTop))  // on the target's rect, but covered
        #expect(off(150, 200, stack) == nil)  // a visible part of the target
        #expect(off(50, 50, stack) == .some(behind))
        #expect(off(250, 200, stack, kind: .scroll) != nil)
        #expect(off(250, 200, [target, onTop, behind]) == nil)  // target in front
        #expect(CaptureSource.offTarget([OSEvent(.mouseUp)], stack: stack, pointer: (250, 200)) == nil)
    }
}
