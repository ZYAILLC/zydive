// Portions derived from Freefall (MIT). See NOTICE.
import Foundation
import Testing

@testable import AppCore

private func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> ScreenRect {
    ScreenRect(x: x, y: y, width: w, height: h)
}

private func pt(_ x: Double, _ y: Double) -> ScreenPoint { ScreenPoint(x: x, y: y) }

private func shape(_ s: DrawCommand.Shape, _ set: (inout DrawCommand) -> Void = { _ in }) -> DrawCommand {
    var d = DrawCommand(shape: s)
    set(&d)
    return d
}

@Suite struct DrawBoardTests {
    func item(_ s: DrawCommand.Shape = .box, id: String? = nil, keep: Bool = false, at t: Double = 0, window: UInt32? = nil)
        -> DrawItem
    {
        let d = shape(s) { d in
            (d.x, d.y, d.width, d.height) = (0, 0, 10, 10)
            d.text = s == .answer ? "a" : nil
            d.id = id
            d.keep = keep
        }
        return DrawItem(command: d, place: DrawPlacement(rect: rect(0, 0, 10, 10)), start: t, window: window)
    }

    @Test func tooManyOnScreenPushesOutTheOldestNotKept() throws {
        var b = DrawBoard()
        try b.add(item(id: "k", keep: true))
        var first: String?
        for i in 0..<(DrawLimits.maxOnScreen - 1) {
            let it = item(at: Double(i))
            if first == nil { first = it.id }
            try b.add(it)
        }
        #expect(b.items.count == DrawLimits.maxOnScreen)
        let evicted = try b.add(item(at: 99))
        let firstID = try #require(first)
        #expect(evicted == [firstID])
        #expect(b.items.count == DrawLimits.maxOnScreen && b.items.contains { $0.name == "k" })
    }

    @Test func keptDrawingsAreCapped() throws {
        var b = DrawBoard()
        for i in 0..<DrawLimits.maxKept { try b.add(item(id: "k\(i)", keep: true)) }
        #expect(throws: DrawError.self) { try b.add(item(keep: true)) }
        // Redrawing a kept one by its id replaces it.
        try b.add(item(id: "k0", keep: true))
        #expect(b.kept == DrawLimits.maxKept)
        #expect(b.erase(name: "k0") != nil && b.kept == DrawLimits.maxKept - 1)
    }

    @Test func aScreenFullOfKeptDrawingsRefusesMore() throws {
        var b = DrawBoard()
        b.maxOnScreen = 2
        try b.add(item(id: "a", keep: true))
        try b.add(item(id: "b", keep: true))
        #expect(throws: DrawError.limit("draw_limit: 2 drawings on screen; clear first")) { try b.add(item()) }
    }

    @Test func sameIdReplaces() throws {
        var b = DrawBoard()
        try b.add(item(id: "a"))
        var moved = item(id: "a")
        moved.place = DrawPlacement(rect: rect(50, 50, 5, 5))
        try b.add(moved)
        #expect(b.items.count == 1 && b.items[0].place.rect.minX == 50)
    }

    @Test func eraseDismissMoveAndExpire() throws {
        var b = DrawBoard()
        try b.add(item(id: "a", keep: true, window: 7))
        try b.add(item(id: "b", window: 8))
        try b.add(item(.answer, id: "c"))
        #expect(b.move(window: 7, dx: 50, dy: -2).count == 1)
        #expect(b.items.first { $0.name == "a" }?.place.rect.origin == pt(50, -2))
        #expect(b.dismiss(window: 8).map(\.name) == ["b"])
        #expect(b.erase(touching: rect(0, 0, 3, 3)).map(\.name) == ["c"])  // the answer's place
        try b.add(item(id: "d", at: 0))
        b.expire(at: DrawLimits.drawOn + DrawLimits.life + 0.9)
        #expect(b.items.map(\.name) == ["a"])  // d faded out; a is kept
        #expect(b.clear() > 0 && b.items.isEmpty)
    }

    @Test func fadeAndDrawOn() {
        let it = item(at: 10)
        #expect(it.opacity(at: 10) == 0 && it.opacity(at: 10.2) == 1)
        #expect(it.opacity(at: it.until + 0.4) > 0 && it.opacity(at: it.until + 0.4) < 1 && it.opacity(at: it.until + 0.81) == 0)
        #expect(it.progress(at: 10) == 0 && it.progress(at: 10.45) == 1 && it.progress(at: 10.1) > 0.4)
        #expect(it.progress(at: 10, reduceMotion: true) == 1)  // Reduce Motion: drawn at once
        let kept = item(keep: true)
        #expect(kept.keep && kept.opacity(at: 1e6) == 1)
        #expect(item(.answer).keep)  // the answer stays until dismissed
    }
}

@Suite struct DrawGeometryTests {
    let main = DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 1512, heightPt: 982, scale: 2)
    let left = DisplayGeometry(id: 2, x: -1920, y: 100, widthPt: 1920, heightPt: 1080, scale: 1)
    let above = DisplayGeometry(id: 3, x: 200, y: -1440, widthPt: 2560, heightPt: 1440, scale: 2)

    @Test func panelsCoverEachDisplayInAppKitCoordinates() {
        let h = main.heightPt
        #expect(OverlayGeometry.appKitFrame(of: main, mainHeight: h) == rect(0, 0, 1512, 982))
        // Quartz y 100..1180 down from the main top is AppKit y -198..882 up from the main bottom.
        #expect(OverlayGeometry.appKitFrame(of: left, mainHeight: h) == rect(-1920, -198, 1920, 1080))
        #expect(OverlayGeometry.appKitFrame(of: above, mainHeight: h) == rect(200, 982, 2560, 1440))
        #expect(OverlayGeometry.local(pt(-1900, 120), in: left) == pt(20, 20))
        #expect(OverlayGeometry.local(pt(300, -1400), in: above) == pt(100, 40))
    }

    @Test func aDrawingOnTheSeamIsDrawnByBothPanels() {
        let ds = [main, left, above]
        #expect(Set(OverlayGeometry.displays(touching: rect(-40, 200, 80, 30), in: ds).map(\.id)) == [1, 2])
        #expect(OverlayGeometry.displays(touching: rect(500, -50, 10, 10), in: ds).map(\.id) == [3])
        #expect(OverlayGeometry.display(for: pt(-10, 50), in: ds)?.id == 1)  // off every display: the nearest
        #expect(OverlayGeometry.display(for: pt(-500, 500), in: ds)?.id == 2)
    }

    @Test func retinaFramesOfASecondaryDisplayLandOnIt() throws {
        // A 1280-wide frame of the 2560x1440 pt display above (scale 2, long edge capped).
        let (w, h) = Mapping.frameSize(widthPt: above.widthPt, heightPt: above.heightPt, scale: above.scale)
        let m = Mapping(shotW: w, shotH: h, display: above)
        let box = shape(.box) { ($0.x, $0.y, $0.width, $0.height) = (0, 0, 640, 360) }
        let p = try #require(DrawGeometry.place(box, mapping: m))
        #expect(abs(p.rect.minX - 200) < 1.1 && abs(p.rect.minY + 1440) < 1.1)
        #expect(abs(p.rect.width - 1280) < 0.01 && abs(p.rect.height - 720) < 0.01)  // points, not pixels
        let circle = shape(.circle) { ($0.x, $0.y, $0.radius) = (640, 360, 100) }
        let ring = try #require(DrawGeometry.place(circle, mapping: m))
        #expect(abs(ring.rect.width - 400) < 0.01)
        let pen = shape(.pen) {
            ($0.x, $0.y) = (10, 10)
            $0.moves = [DrawPoint(100, 0), DrawPoint(0, 50)]
        }
        let ink = try #require(DrawGeometry.place(pen, mapping: m))
        #expect(ink.points.count == 3)
        #expect(abs(ink.points[1].x - ink.points[0].x - 200) < 0.2 && abs(ink.points[2].y - ink.points[1].y - 100) < 0.2)
        #expect(OverlayGeometry.pixelAligned(10.3, scale: 2) == 10.5 && OverlayGeometry.pixelAligned(10.3, scale: 1) == 10)
    }

    @Test func parsedLinesLandWhereTheyWereWritten() throws {
        let d = DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 256, heightPt: 192, scale: 1)
        let m = Mapping(shotW: 128, shotH: 96, display: d)
        let arrow = try #require(drawing(#"arrow 10 80 40 18 "Go""#))
        let a = try #require(DrawGeometry.place(arrow, mapping: m))
        #expect(a.points == [pt(21, 161), pt(81, 37)] && a.anchor == pt(21, 161))
        let strokeLine = try #require(drawing("stroke 0 0 10 0 10 10"))
        let stroke = try #require(DrawGeometry.place(strokeLine, mapping: m))
        #expect(stroke.rect == rect(1, 1, 20, 20) && stroke.points.count == 3)
        let labelLine = try #require(drawing(#"label 64 48 "Here""#))
        let label = try #require(DrawGeometry.place(labelLine, mapping: m))
        #expect(label.anchor == pt(129, 97))
        #expect(DrawGeometry.place(arrow, mapping: nil) == nil)  // no frame: nowhere to draw
    }

    @Test func elementShapesFollowTheElement() throws {
        let el = rect(400, 300, 80, 24)
        let onElement = { (s: DrawCommand.Shape) in shape(s) { $0.element = ElementRef(number: 1, table: "t") } }
        let box = try #require(DrawGeometry.place(onElement(.box), mapping: nil, element: el))
        #expect(box.rect == el.insetBy(dx: -4, dy: -4))
        let step = try #require(DrawGeometry.place(onElement(.step), mapping: nil, element: el))
        #expect(step.anchor == pt(396, 312))  // on the element's left edge
        // An arrow comes in from inside the display and stops short of the element.
        let bounds = rect(0, 0, 1512, 982)
        let arrow = try #require(DrawGeometry.place(onElement(.arrow), mapping: nil, element: el, bounds: bounds))
        let (a, b) = (arrow.points[0], arrow.points[1])
        #expect(bounds.contains(a) && !el.contains(b) && el.insetBy(dx: -7, dy: -7).contains(b))
        // Near the top-left corner it comes from another side.
        let (s, _) = DrawGeometry.arrowToElement(rect(10, 10, 40, 20), bounds: bounds)
        #expect(bounds.insetBy(dx: 12, dy: 12).contains(s))
        #expect(DrawGeometry.place(shape(.answer) { $0.text = "x" }, mapping: nil) == nil)  // the overlay picks the place
        // An element drawing whose element is gone is not drawn.
        #expect(DrawGeometry.place(onElement(.box), mapping: nil, element: nil) == nil)
    }

    @Test func arrowsCurveUpAndSmoothPathsPassThroughTheirPoints() throws {
        let c = try #require(DrawGeometry.arrowControl(from: pt(0, 100), to: pt(200, 100)))
        #expect(c.y < 100 && abs(c.x - 100) < 0.01)
        #expect(DrawGeometry.arrowControl(from: .zero, to: pt(5, 5), straight: true) == nil)
        let angle = DrawGeometry.headAngle(from: pt(0, 0), to: pt(10, 0), control: nil)
        let (h1, h2) = DrawGeometry.headCorners(tip: pt(10, 0), angle: angle)
        #expect(h1.x < 10 && h2.x < 10 && h1.y * h2.y < 0)  // both behind the tip, one on each side
        let pts = [pt(0, 0), pt(50, 40), pt(100, 0)]
        let segs = Smooth.segments(pts)
        #expect(segs.count == 2 && segs[0].end == pts[1] && segs[1].end == pts[2])
        #expect(abs(Polyline.length([.zero, pt(3, 4)]) - 5) < 1e-9)
        #expect(Polyline.point([.zero, pt(10, 0), pt(10, 10)], at: 0.75) == pt(10, 5))
        #expect(Polyline.duration([.zero, pt(700, 0)], speed: 700) == 1)
        #expect(Polyline.duration([.zero, pt(1, 0)], speed: 700) == 0.2)
    }

    @Test func cardsStayOnTheDisplay() {
        let d = rect(0, 0, 1512, 982)
        let size = ScreenSize(width: 380, height: 300)
        // No target: the top-right corner, under the menu bar.
        #expect(OverlayGeometry.placeCard(size: size, near: nil, in: d) == rect(1512 - 16 - 380, 40, 380, 300))
        // Right of the target, else left of it near the right edge.
        let r = OverlayGeometry.placeCard(size: size, near: rect(100, 200, 50, 20), in: d)
        #expect(r.minX == 164 && r.minY == 200)
        let l = OverlayGeometry.placeCard(size: size, near: rect(1400, 200, 50, 20), in: d)
        #expect(l.maxX <= 1386 && d.contains(l.origin) && l.maxY <= d.maxY)
        let low = OverlayGeometry.placeCard(size: size, near: rect(100, 900, 50, 20), in: d)
        #expect(low.maxY <= 982 - 16)
    }

    @Test func colours() throws {
        #expect(DrawColor.rgba("red")?.r == 1)
        let green = try #require(DrawColor.rgba("#00ff00"))
        #expect(green == (0, 1, 0, 1))
        #expect(DrawColor.rgba("#0000ff80").map { abs($0.a - 128.0 / 255) < 1e-9 && $0.b == 1 } == true)
        #expect(DrawColor.rgba("chartreuse") == nil && DrawColor.rgba(nil) == nil && DrawColor.rgba("#+0ff00") == nil)
    }
}

/// Which of this app's windows reach the frames sent to the model.
@Suite struct CaptureOwnWindowTests {
    let draw: [UInt32] = [41, 42], other: UInt32 = 7, island: UInt32 = 50

    @Test func drawingsAreInTheFramesWhenShown() {
        let f = OwnWindowFilter.choose(includeOwn: false, drawVisible: true, drawWindows: draw)
        #expect(f == .excludeApp(except: draw))
        #expect(f.shows(41, isOurs: true) && f.shows(42, isOurs: true))
        #expect(!f.shows(island, isOurs: true) && f.shows(other, isOurs: false))  // the rest of the app stays out
    }

    @Test func hidingThemKeepsThemOutOfEveryFrame() {
        for includeOwn in [false, true] {
            let f = OwnWindowFilter.choose(includeOwn: includeOwn, drawVisible: false, drawWindows: draw)
            #expect(!f.shows(41, isOurs: true) && !f.shows(42, isOurs: true), "includeOwn \(includeOwn)")
            #expect(f.shows(other, isOurs: false))
            #expect(f.shows(island, isOurs: true) == includeOwn)
        }
        #expect(OwnWindowFilter.choose(includeOwn: true, drawVisible: true, drawWindows: draw) == .excludeWindows([]))
    }
}

@Suite struct AnswerBlockTests {
    @Test func shortAnswerIsOneParagraph() {
        #expect(AnswerBlock.parse("The **Search** box is at the top.") == [.paragraph("The **Search** box is at the top.")])
    }

    @Test func longAnswerKeepsItsStructure() {
        let text = """
            ## Export a PDF
            Open the file first.
            It must be saved.

            1. Choose File > Export.
            2) Pick `PDF`.
            - Quality: Best
            * Pages: All
            ```
            cmd+shift+e
            ```
            ---
            Done.
            """
        #expect(
            AnswerBlock.parse(text) == [
                .heading(level: 2, text: "Export a PDF"), .paragraph("Open the file first. It must be saved."),
                .numbered(n: 1, text: "Choose File > Export."), .numbered(n: 2, text: "Pick `PDF`."),
                .bullet("Quality: Best"), .bullet("Pages: All"), .code("cmd+shift+e"), .rule, .paragraph("Done."),
            ])
        #expect(AnswerBlock.plain("  x \n") == "x")
        // An unclosed code block keeps its lines.
        #expect(AnswerBlock.parse("```\na\nb") == [.code("a\nb")])
    }

    @Test func historySummaries() {
        let saved = shape(.box) { $0.label = "Save" }
        #expect(DrawSummary(saved).kind == .highlighted)
        #expect(DrawSummary(saved).text == "Save" && DrawSummary(saved).key == "history.draw.highlighted.named")
        let step = DrawSummary(shape(.step) { $0.stepNumber = 2 })
        #expect(step.kind == .step && step.step == 2 && step.key == "history.draw.step")
        let answer = DrawSummary(shape(.answer) { $0.text = "long" })
        #expect(answer.kind == .answered && answer.text == nil)
        let long = DrawSummary(shape(.label) { $0.text = String(repeating: "\u{1F600}", count: 60) })
        #expect(long.text?.unicodeScalars.count == 40)
    }
}
