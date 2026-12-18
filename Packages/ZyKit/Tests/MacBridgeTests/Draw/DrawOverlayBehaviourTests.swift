import AppCore
import CoreGraphics
import Foundation
import Testing

@testable import MacBridge

/// One panel per display and the coordinates each one draws in, with fake
/// displays (negative origins, Retina and not) and fake panels.
@MainActor @Suite struct DrawDisplayTests {
    @Test func onePanelPerDisplayAtItsAppKitFrame() {
        let rig = OverlayRig()
        rig.overlay.show()
        #expect(rig.maker.made.count == 3)
        #expect(rig.maker.made.allSatisfy { $0.shown })
        let frames = Dictionary(uniqueKeysWithValues: rig.maker.made.map { ($0.display.id, $0.appKitFrame) })
        // AppKit's origin is the main display's bottom-left; Y goes up.
        #expect(frames[1] == CGRect(x: 0, y: 0, width: 1512, height: 982))
        #expect(frames[2] == CGRect(x: -1920, y: 982 - (-98 + 1080), width: 1920, height: 1080))
        #expect(frames[3] == CGRect(x: 200, y: 982, width: 2560, height: 1440))
        // Captures leave the panels out (they are not visible to the model by default).
        #expect(rig.published.last?.0 == rig.maker.made.map(\.windowID))
        #expect(rig.published.last?.1 == false)
    }

    @Test func screenshotPixelsLandOnTheirOwnDisplay() async throws {
        let rig = OverlayRig()
        // A 1280-wide frame of the left display (1920 pt at 1x): 1.5 points per pixel.
        let m = Mapping(shotW: 1280, shotH: 720, display: FakeDisplays.left)
        try await rig.overlay.draw(cmd(.box) { $0.x = 100; $0.y = 100; $0.width = 200; $0.height = 100 }, on: DrawTarget(mapping: m))
        let place = try #require(rig.overlay.items.first).place
        // Pixel 100's centre is 150.75 pt into the display (rounded to 0.1);
        // the box starts at its corner.
        #expect(abs(place.rect.minX - (-1920 + 150)) < 0.06)
        #expect(abs(place.rect.minY - (-98 + 150)) < 0.06)
        #expect(abs(place.rect.width - 300) < 0.01 && abs(place.rect.height - 150) < 0.01)

        let left = CGRect(OverlayGeometry.frame(of: FakeDisplays.left))
        let main = CGRect(OverlayGeometry.frame(of: FakeDisplays.main))
        #expect(rig.overlay.scene(for: left).items.count == 1)
        #expect(rig.overlay.scene(for: main).items.isEmpty)

        // Drawn into the left panel: its left edge is 150 pt into the display.
        let bmp = Bitmap(rig.overlay.scene(for: left).withTime(rig.clock.now() + 1))
        #expect(bmp.at(-1920 + 150, 100).near(Ink.primary))
        #expect(bmp.at(-1920 + 120, 100).clear)
    }

    @Test func retinaDisplayMapsThroughPointsNotPixels() async throws {
        let rig = OverlayRig()
        // The main display is 1512 x 982 pt at 2x; its frame is 1280 x 831.
        let m = Mapping(shotW: 1280, shotH: 831, display: FakeDisplays.main)
        try await rig.overlay.draw(cmd(.circle) { $0.x = 640; $0.y = 415; $0.radius = 50 }, on: DrawTarget(mapping: m))
        let r = try #require(rig.overlay.items.first).place.rect
        let k = 1512.0 / 1280
        #expect(abs(r.width - 100 * k) < 0.01)
        #expect(abs(r.midX - (640.5 * k)) < 0.01)
    }

    @Test func aShapeAcrossTwoDisplaysShowsOnBoth() async throws {
        let rig = OverlayRig()
        // An element straddling the edge between the left and the main display.
        let element = CGRect(x: -50, y: 300, width: 100, height: 40)
        try await rig.overlay.draw(
            cmd(.box) { $0.element = ElementRef(number: 3, table: "e1") },
            on: DrawTarget(element: element, follow: FakeFollow(key: 1, frame: element)))
        let left = CGRect(OverlayGeometry.frame(of: FakeDisplays.left))
        let main = CGRect(OverlayGeometry.frame(of: FakeDisplays.main))
        let above = CGRect(OverlayGeometry.frame(of: FakeDisplays.above))
        #expect(rig.overlay.scene(for: left).items.count == 1)
        #expect(rig.overlay.scene(for: main).items.count == 1)
        #expect(rig.overlay.scene(for: above).items.isEmpty)
        // Each panel draws its own part of the top edge (4 pt outside the element).
        let leftPx = Bitmap(rig.overlay.scene(for: left).withTime(rig.clock.now() + 1))
        let mainPx = Bitmap(rig.overlay.scene(for: main).withTime(rig.clock.now() + 1))
        #expect(leftPx.at(-30, 296).near(Ink.primary))
        #expect(mainPx.at(30, 296).near(Ink.primary))
        #expect(mainPx.at(30, 250).clear)
    }

    @Test func cardsBelongToOneDisplayOnly() async throws {
        let rig = OverlayRig()
        let card = cmd(.card) {
            $0.x = 10
            $0.y = 400
            $0.text = "Right here"
        }
        try await rig.overlay.draw(card, on: DrawTarget(mapping: unitMapping(FakeDisplays.main)))
        let left = CGRect(OverlayGeometry.frame(of: FakeDisplays.left))
        let main = CGRect(OverlayGeometry.frame(of: FakeDisplays.main))
        #expect(rig.overlay.scene(for: main).items.count == 1)
        #expect(rig.overlay.scene(for: left).items.isEmpty)
    }

    @Test func answerWithoutPlaceGoesToThePointersDisplay() async throws {
        let rig = OverlayRig()
        rig.pointer = CGPoint(x: 1000, y: -700)  // on the display above
        try await rig.overlay.draw(cmd(.answer) { $0.text = "Done." })
        let above = CGRect(OverlayGeometry.frame(of: FakeDisplays.above))
        let main = CGRect(OverlayGeometry.frame(of: FakeDisplays.main))
        #expect(rig.overlay.scene(for: above).items.count == 1)
        #expect(rig.overlay.scene(for: main).items.isEmpty)
        // Answers stay until cleared.
        rig.advance(60)
        #expect(rig.overlay.items.count == 1)
    }

    @Test func removedDisplayTakesItsDrawingsAndRehomesTheAnswer() async throws {
        let rig = OverlayRig()
        rig.overlay.show()
        try await rig.overlay.draw(
            cmd(.box) { $0.x = 10; $0.y = 10; $0.width = 50; $0.height = 50; $0.id = "far" },
            on: DrawTarget(mapping: unitMapping(FakeDisplays.left)))
        try await rig.overlay.draw(
            cmd(.box) { $0.x = 10; $0.y = 10; $0.width = 50; $0.height = 50; $0.id = "near" },
            on: DrawTarget(mapping: unitMapping(FakeDisplays.main)))
        rig.pointer = CGPoint(x: -1000, y: 300)
        try await rig.overlay.draw(cmd(.answer) { $0.text = "Here." })

        rig.screens.list = [FakeDisplays.main]
        rig.overlay.displaysChanged()
        #expect(rig.maker.live.count == 1)
        #expect(Set(rig.overlay.items.compactMap(\.name)) == ["near"])
        #expect(rig.overlay.items.count == 2)
        let answer = try #require(rig.overlay.items.first { $0.command.shape == .answer })
        #expect(FakeDisplays.main.contains(answer.place.anchor.x, answer.place.anchor.y))
        #expect(rig.notices.contains(DrawNotice(.dismissed, ids: ["far"], cause: .overlay)))
    }
}

extension DrawScene {
    func withTime(_ t: Double) -> DrawScene {
        var s = self
        s.time = t
        return s
    }
}

/// Drawings follow their window as it moves and go when it closes, with a
/// fake window mover; `#N` drawings follow their element.
@MainActor @Suite struct DrawFollowTests {
    static let windowFrame = CGRect(x: 100, y: 100, width: 600, height: 400)

    func boxOnWindow(_ rig: OverlayRig, window: FakeFollow, name: String? = "save") async throws {
        try await rig.overlay.draw(
            cmd(.box) {
                $0.x = 200
                $0.y = 200
                $0.width = 80
                $0.height = 30
                $0.id = name
            }, on: DrawTarget(mapping: unitMapping(FakeDisplays.main), window: window))
    }

    @Test func shapesMoveWithTheirWindowAndTheModelHearsOnceItSettles() async throws {
        let rig = OverlayRig()
        let window = FakeFollow(key: 42, frame: Self.windowFrame)
        try await boxOnWindow(rig, window: window)
        let before = try #require(rig.overlay.items.first).place.rect
        #expect(rig.overlay.items.first?.window == 42)

        window.move(dx: 50, dy: 30)
        await rig.overlay.track()
        let after = try #require(rig.overlay.items.first).place.rect
        #expect(after == before.offsetBy(dx: 50, dy: 30))

        // Still moving: no notice yet; once it stood still for half a second, one.
        rig.advance(0.2)
        window.move(dx: 10, dy: 0)
        await rig.overlay.track()
        rig.advance(0.2)
        #expect(rig.notices.isEmpty)
        rig.advance(0.4)
        #expect(rig.notices == [DrawNotice(.moved, ids: ["save"], cause: .overlay)])
        #expect(try #require(rig.overlay.items.first).place.rect == before.offsetBy(dx: 60, dy: 30))
        rig.advance(1)
        #expect(rig.notices.count == 1)
    }

    @Test func aMoveRightAfterDrawingIsNotMissed() async throws {
        let rig = OverlayRig()
        let window = FakeFollow(key: 7, frame: Self.windowFrame)
        try await boxOnWindow(rig, window: window)
        let before = try #require(rig.overlay.items.first).place.rect
        // The window moves before the first tracking pass.
        window.move(dx: -20, dy: 0)
        await rig.overlay.track()
        #expect(try #require(rig.overlay.items.first).place.rect == before.offsetBy(dx: -20, dy: 0))
    }

    @Test func closedOrMinimizedWindowTakesItsDrawings() async throws {
        let rig = OverlayRig()
        let window = FakeFollow(key: 42, frame: Self.windowFrame)
        let other = FakeFollow(key: 43, frame: CGRect(x: 800, y: 100, width: 300, height: 300))
        try await boxOnWindow(rig, window: window)
        try await rig.overlay.draw(
            cmd(.circle) { $0.x = 900; $0.y = 200; $0.radius = 20 },
            on: DrawTarget(mapping: unitMapping(FakeDisplays.main), window: other))
        window.set(.gone)
        await rig.overlay.track()
        #expect(rig.overlay.items.count == 1)
        #expect(rig.overlay.items.first?.window == 43)
        #expect(rig.notices == [DrawNotice(.dismissed, ids: ["save"], cause: .overlay)])
        #expect(rig.overlay.windows[42] == nil)
    }

    @Test func noAnswerFromASlowWindowLeavesDrawingsInPlace() async throws {
        let rig = OverlayRig()
        let window = FakeFollow(key: 42, frame: Self.windowFrame)
        try await boxOnWindow(rig, window: window)
        let before = try #require(rig.overlay.items.first).place.rect
        window.set(.unknown)
        await rig.overlay.track()
        #expect(rig.overlay.items.first?.place.rect == before)
        #expect(rig.notices.isEmpty)
    }

    @Test func coordinateDrawingsFindTheWindowUnderThem() async throws {
        let window = FakeFollow(key: 9, frame: Self.windowFrame)
        let locator = FakeLocator([(Self.windowFrame, window)])
        let rig = OverlayRig(locator: locator)
        // The arrow's tail is outside the window; its head is in it.
        try await rig.overlay.draw(
            cmd(.arrow) {
                $0.x1 = 20
                $0.y1 = 20
                $0.x2 = 300
                $0.y2 = 250
            }, on: DrawTarget(mapping: unitMapping(FakeDisplays.main)))
        let probe = try #require(locator.questions.first)
        #expect(abs(probe.x - 300.5) < 0.01 && abs(probe.y - 250.5) < 0.01)
        #expect(rig.overlay.items.first?.window == 9)
        window.move(dx: 0, dy: 40)
        await rig.overlay.track()
        let pts = try #require(rig.overlay.items.first).place.points
        #expect(abs(pts[1].y - 290.5) < 0.01)

        // Off every window: nothing to follow.
        try await rig.overlay.draw(
            cmd(.box) { $0.x = 1000; $0.y = 800; $0.width = 10; $0.height = 10 },
            on: DrawTarget(mapping: unitMapping(FakeDisplays.main)))
        #expect(rig.overlay.items.last?.window == nil)
    }

    @Test func elementDrawingsAreRePlacedAroundTheElement() async throws {
        let rig = OverlayRig()
        let element = FakeFollow(key: 500, frame: CGRect(x: 300, y: 300, width: 120, height: 24))
        let d = cmd(.box) {
            $0.element = ElementRef(number: 4, table: "e1")
            $0.id = "field"
        }
        try await rig.overlay.draw(d, on: DrawTarget(element: CGRect(x: 300, y: 300, width: 120, height: 24), follow: element))
        let first = try #require(rig.overlay.items.first)
        #expect(first.onElement)
        #expect(first.place.rect == ScreenRect(x: 296, y: 296, width: 128, height: 32))

        // The element grows and moves (the window was resized).
        element.set(.frame(CGRect(x: 340, y: 310, width: 200, height: 30)))
        await rig.overlay.track()
        #expect(rig.overlay.items.first?.place.rect == ScreenRect(x: 336, y: 306, width: 208, height: 38))
        rig.advance(0.6)
        #expect(rig.notices == [DrawNotice(.moved, ids: ["field"], cause: .overlay)])

        element.set(.gone)
        await rig.overlay.track()
        #expect(rig.overlay.items.isEmpty)
        #expect(rig.notices.last == DrawNotice(.dismissed, ids: ["field"], cause: .overlay))
    }

    @Test func zeroSizeElementCountsAsGone() {
        #expect(AXFollowTarget.classify(CGRect(x: 10, y: 10, width: 0, height: 20)) == .gone)
        #expect(AXFollowTarget.classify(CGRect(x: 10, y: 10, width: 5, height: 20)) == .frame(CGRect(x: 10, y: 10, width: 5, height: 20)))
    }

    @Test func windowsNoDrawingSitsOnAreNotReadAgain() async throws {
        let rig = OverlayRig()
        let window = FakeFollow(key: 42, frame: Self.windowFrame)
        try await boxOnWindow(rig, window: window)
        rig.advance(DrawLimits.life + 2)
        #expect(rig.overlay.items.isEmpty)
        await rig.overlay.track()
        let reads = window.reads
        await rig.overlay.track()
        #expect(window.reads == reads)
        #expect(rig.overlay.windows.isEmpty)
    }

    @Test func liveLocatorPicksTheTargetsWindowUnderThePoint() {
        typealias W = LiveWindowLocator.WindowInfo
        let me: pid_t = 1
        let ws = [
            W(id: 1, pid: me, layer: 0, alpha: 1, frame: CGRect(x: 0, y: 0, width: 500, height: 500)),  // ours
            W(id: 2, pid: 20, layer: 25, alpha: 1, frame: CGRect(x: 0, y: 0, width: 500, height: 500)),  // a status item
            W(id: 3, pid: 30, layer: 0, alpha: 0, frame: CGRect(x: 0, y: 0, width: 500, height: 500)),  // invisible
            W(id: 4, pid: 40, layer: 0, alpha: 1, frame: CGRect(x: 0, y: 0, width: 300, height: 300)),
            W(id: 5, pid: 50, layer: 0, alpha: 1, frame: CGRect(x: 0, y: 0, width: 400, height: 400)),
        ]
        #expect(LiveWindowLocator.pick(ws, at: CGPoint(x: 100, y: 100), pid: nil, excluding: me)?.id == 4)
        #expect(LiveWindowLocator.pick(ws, at: CGPoint(x: 100, y: 100), pid: 50, excluding: me)?.id == 5)
        #expect(LiveWindowLocator.pick(ws, at: CGPoint(x: 350, y: 350), pid: nil, excluding: me)?.id == 5)
        #expect(LiveWindowLocator.pick(ws, at: CGPoint(x: 450, y: 450), pid: nil, excluding: me) == nil)
    }
}

/// When drawings go away on their own, and what the user and the model can clear.
@MainActor @Suite struct DrawAutoClearTests {
    func box(_ name: String? = nil, keep: Bool = false, x: Int = 10) -> DrawCommand {
        cmd(.box) {
            $0.x = x
            $0.y = 10
            $0.width = 40
            $0.height = 40
            $0.id = name
            $0.keep = keep
        }
    }

    var target: DrawTarget { DrawTarget(mapping: unitMapping(FakeDisplays.main)) }

    @Test func drawingsFadeAfterTheirLifeUnlessKept() async throws {
        let rig = OverlayRig()
        try await rig.overlay.draw(box("a"), on: target)
        try await rig.overlay.draw(box("b", keep: true, x: 100), on: target)
        rig.advance(DrawLimits.drawOn + DrawLimits.life + 0.4)
        #expect(rig.overlay.items.count == 2)  // still fading
        rig.advance(0.5)
        #expect(rig.overlay.items.compactMap(\.name) == ["b"])
        rig.advance(3600)
        #expect(rig.overlay.items.compactMap(\.name) == ["b"])
        // Fading is not something the model needs to hear about.
        #expect(rig.notices.isEmpty)
    }

    @Test func userClearIsReportedModelClearIsNot() async throws {
        let rig = OverlayRig()
        try await rig.overlay.draw(box("a"), on: target)
        try rig.overlay.point(at: CGPoint(x: 50, y: 50), label: "here")
        rig.overlay.clear(byUser: false)
        #expect(rig.overlay.items.isEmpty && rig.overlay.pointer == nil)
        #expect(rig.notices.isEmpty)

        try await rig.overlay.draw(box("a"), on: target)
        try await rig.overlay.draw(box(keep: true, x: 100), on: target)
        rig.overlay.clear(byUser: true)
        #expect(rig.overlay.items.isEmpty)
        #expect(rig.notices == [DrawNotice(.cleared, ids: ["a"], cause: .user)])
        // Clearing nothing says nothing.
        rig.overlay.clear(byUser: true)
        #expect(rig.notices.count == 1)
    }

    @Test func pausingClearsAndRefusesUntilResumed() async throws {
        let rig = OverlayRig()
        try await rig.overlay.draw(box("a"), on: target)
        rig.overlay.setPaused(true)
        #expect(rig.overlay.items.isEmpty)
        await #expect(throws: DrawRefusal.paused) { try await rig.overlay.draw(box("b"), on: target) }
        #expect(throws: DrawRefusal.paused) { try rig.overlay.point(at: .zero) }
        rig.overlay.setPaused(false)
        try await rig.overlay.draw(box("b"), on: target)
        #expect(rig.notices.map(\.event) == [.paused, .resumed])
        #expect(DrawRefusal.paused.reason.hasPrefix("draw_paused"))
    }

    @Test func eraseByNameAndByArea() async throws {
        let rig = OverlayRig()
        try await rig.overlay.draw(box("a", x: 10), on: target)
        try await rig.overlay.draw(box("b", x: 200), on: target)
        try await rig.overlay.draw(box("c", x: 400), on: target)
        try await rig.overlay.draw(cmd(.erase) { $0.id = "b" }, on: target)
        #expect(rig.overlay.items.compactMap(\.name) == ["a", "c"])
        try await rig.overlay.draw(cmd(.erase) { $0.x = 380; $0.y = 0; $0.width = 100; $0.height = 100 }, on: target)
        #expect(rig.overlay.items.compactMap(\.name) == ["a"])
    }

    @Test func sameNameReplacesTheDrawing() async throws {
        let rig = OverlayRig()
        try await rig.overlay.draw(box("a", x: 10), on: target)
        try await rig.overlay.draw(box("a", x: 300), on: target)
        #expect(rig.overlay.items.count == 1)
        #expect(abs((rig.overlay.items.first?.place.rect.minX ?? 0) - 300) < 1)
    }

    @Test func tooManyKeptDrawingsAreRefusedAndOldOnesMakeRoom() async throws {
        let rig = OverlayRig()
        for i in 0..<DrawLimits.maxKept { try await rig.overlay.draw(box(keep: true, x: i * 50), on: target) }
        await #expect(throws: DrawRefusal.self) { try await rig.overlay.draw(box(keep: true, x: 900), on: target) }
        for i in 0..<(DrawLimits.maxOnScreen - DrawLimits.maxKept) { try await rig.overlay.draw(box("t\(i)", x: i * 20), on: target) }
        #expect(rig.overlay.items.count == DrawLimits.maxOnScreen)
        let pushed = try await rig.overlay.draw(box("new"), on: target)
        #expect(pushed.count == 1)
        #expect(rig.overlay.items.count == DrawLimits.maxOnScreen)
        #expect(!rig.overlay.items.contains { $0.name == "t0" })
    }

    @Test func nothingIsDrawnOverAPasswordField() async throws {
        let rig = OverlayRig()
        rig.overlay.secureFields = { [CGRect(x: 300, y: 300, width: 200, height: 24)] }
        await #expect(throws: DrawRefusal.coversPassword) {
            try await rig.overlay.draw(cmd(.box) { $0.x = 280; $0.y = 290; $0.width = 100; $0.height = 50 }, on: self.target)
        }
        // Its caption would cover it too.
        await #expect(throws: DrawRefusal.coversPassword) {
            try await rig.overlay.draw(
                cmd(.box) {
                    $0.x = 200
                    $0.y = 296
                    $0.width = 60
                    $0.height = 30
                    $0.label = "Type here"
                }, on: self.target)
        }
        try await rig.overlay.draw(cmd(.box) { $0.x = 10; $0.y = 10; $0.width = 40; $0.height = 40 }, on: target)
        #expect(rig.overlay.items.count == 1)
    }

    @Test func elementThatIsGoneHasNoPlace() async throws {
        let rig = OverlayRig()
        let d = cmd(.box) { $0.element = ElementRef(number: 2, table: "e1") }
        await #expect(throws: DrawRefusal.unplaced(.box)) { try await rig.overlay.draw(d, on: DrawTarget()) }
        await #expect(throws: DrawRefusal.unplaced(.line)) { try await rig.overlay.draw(cmd(.line), on: self.target) }
    }

    @Test func pointerGlidesUnlessReduceMotionAndFades() throws {
        let rig = OverlayRig()
        try rig.overlay.point(at: CGPoint(x: 100, y: 100))
        try rig.overlay.point(at: CGPoint(x: 500, y: 300), label: "Wi-Fi")
        let p = try #require(rig.overlay.pointer)
        #expect(p.from == ScreenPoint(x: 100, y: 100))
        let mid = p.tip(at: p.start + DrawPointer.glide / 2, reduceMotion: false)
        #expect(mid.x > 100 && mid.x < 500)
        #expect(p.tip(at: p.start, reduceMotion: true) == ScreenPoint(x: 500, y: 300))
        rig.reduce = true
        let main = CGRect(OverlayGeometry.frame(of: FakeDisplays.main))
        #expect(rig.overlay.scene(for: main).reduceMotion)
        #expect(rig.overlay.scene(for: main).pointer != nil)
        // Not on the other displays.
        #expect(rig.overlay.scene(for: CGRect(OverlayGeometry.frame(of: FakeDisplays.left))).pointer == nil)
        rig.advance(DrawPointer.glide + DrawLimits.life + DrawPointer.fadeOut + 0.1)
        #expect(rig.overlay.pointer == nil)
    }

    @Test func backgroundClicksShowThePointerWithAPulse() {
        let rig = OverlayRig()
        rig.overlay.showClick(at: CGPoint(x: 640, y: 360))
        let p = rig.overlay.pointer
        #expect(p?.purpose == .click)
        #expect(p?.pulse(at: (p?.start ?? 0) + DrawPointer.glide + 0.1, reduceMotion: false) != nil)
        #expect(p?.pulse(at: (p?.start ?? 0) + 0.1, reduceMotion: true) != nil)
    }

    @Test func drawingsShowThePanelsAndModelVisibilityIsPublished() async throws {
        let rig = OverlayRig()
        #expect(!rig.overlay.isShown)
        try await rig.overlay.draw(box(), on: target)
        #expect(rig.overlay.isShown)
        rig.overlay.setVisibleToModel(true)
        #expect(rig.published.last?.1 == true)
        #expect(rig.published.last?.0 == rig.overlay.windowIDs)
        rig.overlay.setVisibleToModel(false)
        #expect(rig.published.last?.1 == false)
        rig.overlay.hide()
        #expect(rig.published.last?.0 == [])
        #expect(rig.maker.made.allSatisfy { $0.removed })
    }

    @Test func changesRedrawThePanels() async throws {
        let rig = OverlayRig()
        rig.overlay.show()
        let before = rig.maker.made.map(\.redraws).reduce(0, +)
        try await rig.overlay.draw(box(), on: target)
        #expect(rig.maker.made.map(\.redraws).reduce(0, +) > before)
        // While drawing on it animates; once settled it does not.
        #expect(rig.overlay.animating)
        rig.advance(1)
        #expect(!rig.overlay.animating)
        // Each panel's scene is what the overlay has.
        let main = try #require(rig.maker.made.first { $0.display.id == 1 })
        #expect(main.scene()?.items.count == 1)
        // A still picture is not drawn again; a fading one is.
        let still = main.redraws
        rig.advance(0.5)
        #expect(main.redraws == still)
        rig.advance(DrawLimits.life)
        #expect(main.redraws > still)
    }
}

/// Drawings on an app go when the app quits, even though reading its
/// elements then fails without saying they are invalid.
@Suite struct DrawFollowProcessTests {
    @Test func aProcessThatExistsIsRunningAndOneThatDoesNotIsNot() {
        #expect(AXFollowTarget.isRunning(getpid()))
        #expect(!AXFollowTarget.isRunning(0))
        #expect(!AXFollowTarget.isRunning(-1))
        // Far above any pid macOS hands out.
        #expect(!AXFollowTarget.isRunning(99_999_999))
    }
}
