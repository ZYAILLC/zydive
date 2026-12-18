import AppCore
import CoreGraphics
import Foundation
import Testing

@testable import MacBridge

/// Every shape rendered offscreen, the way a panel draws it, and checked
/// pixel by pixel: the ink where the shape is, nothing where it is not.
@Suite struct DrawRenderTests {
    static let canvas = CGRect(x: 0, y: 0, width: 200, height: 160)
    /// Drawn on, faded in, not fading yet.
    static let settled = 1.0

    func item(
        _ d: DrawCommand, rect: CGRect = .zero, points: [CGPoint] = [], anchor: CGPoint? = nil, start: Double = 0,
        onElement: Bool = false
    ) -> DrawItem {
        DrawItem(
            command: d,
            place: DrawPlacement(rect: ScreenRect(rect), points: points.map { $0.screen }, anchor: anchor.map { $0.screen }),
            start: start, onElement: onElement)
    }

    func render(
        _ items: [DrawItem], pointer: DrawPointer? = nil, at t: Double = settled, bounds: CGRect = canvas, reduce: Bool = false,
        scale: Double = 1
    ) -> Bitmap {
        Bitmap(DrawScene(items: items, pointer: pointer, time: t, bounds: bounds, reduceMotion: reduce), scale: scale)
    }

    @Test func boxStrokesItsEdgeInThePrimaryColourWithAFaintFill() {
        let bmp = render([item(cmd(.box), rect: CGRect(x: 20, y: 20, width: 100, height: 60))], scale: 2)
        #expect(bmp.at(70, 20).near(Ink.primary), "\(bmp.at(70, 20))")
        #expect(bmp.at(20, 50).near(Ink.primary))
        #expect(bmp.at(120, 50).near(Ink.primary))
        #expect(bmp.at(70, 80).near(Ink.primary))
        let inside = bmp.at(70, 50)
        // A faint fill (8%) of the same colour; un-premultiplying so little alpha is coarse.
        #expect(abs(inside.a - Int(0.08 * 255)) <= 2, "\(inside)")
        #expect(inside.near(RGBA(hex: DrawColor.primary, a: inside.a), 10), "\(inside)")
        #expect(bmp.at(180, 140).clear)
        #expect(bmp.at(5, 5).clear)
    }

    @Test func highlightFillsMoreStronglyThanABox() {
        let bmp = render([item(cmd(.highlight), rect: CGRect(x: 20, y: 20, width: 100, height: 60))])
        let inside = bmp.at(70, 50)
        #expect(inside.near(RGBA(hex: DrawColor.primary, a: Int(0.18 * 255)), 3), "\(inside)")
        #expect(bmp.at(70, 20).near(Ink.primary))
    }

    @Test func circleAndEllipseDrawTheRimAndLeaveTheMiddleClear() {
        let circle = render([item(cmd(.circle), rect: CGRect(x: 40, y: 20, width: 80, height: 80))])
        #expect(circle.at(80, 20).near(Ink.primary))
        #expect(circle.at(40, 60).near(Ink.primary))
        #expect(circle.at(80, 100).near(Ink.primary))
        #expect(circle.at(80, 60).clear)
        // The circle's corner is outside the rim.
        #expect(circle.at(44, 24).clear)

        let ellipse = render([item(cmd(.ellipse), rect: CGRect(x: 20, y: 40, width: 160, height: 60))])
        #expect(ellipse.at(100, 40).near(Ink.primary))
        #expect(ellipse.at(20, 70).near(Ink.primary))
        #expect(ellipse.at(180, 70).near(Ink.primary))
        #expect(ellipse.at(100, 70).clear)
    }

    @Test func lineRunsBetweenItsEnds() {
        let bmp = render([item(cmd(.line), points: [CGPoint(x: 20, y: 80), CGPoint(x: 180, y: 80)])])
        #expect(bmp.at(30, 80).near(Ink.primary))
        #expect(bmp.at(100, 80).near(Ink.primary))
        #expect(bmp.at(170, 80).near(Ink.primary))
        #expect(bmp.at(100, 100).clear)
        #expect(bmp.at(195, 80).clear)
    }

    @Test func straightArrowHasAHeadWiderThanItsShaft() {
        let d = cmd(.arrow) { $0.straight = true }
        let bmp = render([item(d, points: [CGPoint(x: 20, y: 80), CGPoint(x: 180, y: 80)])], scale: 2)
        // Arrows default to the accent colour, as the design draws them.
        #expect(bmp.at(100, 80).near(Ink.accent), "\(bmp.at(100, 80))")
        // 4 pt shaft: 4 pt off the line is only covered by the head.
        #expect(bmp.at(170, 84).near(Ink.accent), "\(bmp.at(170, 84))")
        #expect(bmp.at(100, 86).a < 128)
        #expect(bmp.at(100, 120).clear)
    }

    @Test func curvedArrowBendsUpTheScreen() {
        let bmp = render([item(cmd(.arrow), points: [CGPoint(x: 20, y: 100), CGPoint(x: 180, y: 100)])])
        // Bend = 20% of 160 = 32 up; the curve's middle is half of it.
        #expect(bmp.at(100, 84).near(Ink.accent), "\(bmp.at(100, 84))")
        #expect(!bmp.at(100, 100).near(Ink.accent))
    }

    @Test func strokePenAndMarkerFollowTheirPoints() {
        let stroke = render([item(cmd(.stroke), points: [CGPoint(x: 20, y: 40), CGPoint(x: 100, y: 120), CGPoint(x: 180, y: 40)])])
        #expect(stroke.at(20, 40).near(Ink.primary))
        #expect(stroke.at(100, 120).near(Ink.primary))
        #expect(stroke.at(180, 40).near(Ink.primary))
        #expect(stroke.at(100, 40).clear)

        let pen = render([item(cmd(.pen), points: [CGPoint(x: 20, y: 80), CGPoint(x: 100, y: 80), CGPoint(x: 180, y: 80)])])
        #expect(pen.at(60, 80).near(Ink.primary))
        #expect(pen.at(140, 80).near(Ink.primary))

        // The highlighter: wide, see-through, accent coloured, no halo.
        let marker = render([item(cmd(.marker), points: [CGPoint(x: 20, y: 80), CGPoint(x: 180, y: 80)])])
        let m = marker.at(100, 80)
        #expect(m.near(RGBA(hex: DrawColor.accent, a: Int(0.38 * 255)), 3), "\(m)")
        #expect(marker.at(100, 86).near(m, 3))
        #expect(marker.at(100, 100).clear)
    }

    @Test func stepBadgeIsADiscWithAWhiteRingAndItsNumber() {
        let d = cmd(.step) { $0.stepNumber = 3 }
        let bmp = render([item(d, anchor: CGPoint(x: 100, y: 80))], scale: 2)
        #expect(bmp.at(100, 80 - 17 + 0.5).near(Ink.white, 12), "\(bmp.at(100, 80 - 16.5))")
        #expect(bmp.at(100 - 11, 80 + 9).near(Ink.primary))
        let digit = bmp.count(in: CGRect(x: 94, y: 72, width: 12, height: 16)) { $0.near(Ink.white, 20) }
        #expect(digit > 10)
        #expect(bmp.at(100, 120).clear)
    }

    @Test func labelIsAPillStartingWithTheMark() {
        let d = cmd(.label) { $0.text = "Save" }
        let anchor = CGPoint(x: 100, y: 60)
        let pill = DrawLayout.labelRect("Save", icon: nil, at: anchor)
        let bmp = render([item(d, anchor: anchor)], scale: 2)
        #expect(bmp.at(pill.maxX - 5, pill.midY).near(Ink.primary), "\(bmp.at(pill.maxX - 5, pill.midY))")
        // The mark's white disc, left of the text.
        let disc = bmp.count(in: CGRect(x: pill.minX + 8, y: pill.midY - 7, width: 14, height: 14)) { $0.near(Ink.white, 10) }
        #expect(disc > 20)
        // The words are white on the pill.
        let words = bmp.count(in: CGRect(x: pill.minX + 28, y: pill.minY + 4, width: pill.width - 34, height: pill.height - 8)) {
            $0.near(Ink.white, 30)
        }
        #expect(words > 20)
        #expect(bmp.at(pill.minX - 6, pill.midY).clear)
    }

    @Test func textIsDrawnInItsColourAfterTheMark() {
        let d = cmd(.text) {
            $0.text = "Hello"
            $0.color = "red"
        }
        let at = CGPoint(x: 30, y: 80)
        let bmp = render([item(d, anchor: at)], scale: 2)
        let rect = DrawLayout.textRect("Hello", at: at)
        let red = bmp.count(in: rect) { $0.near(Ink.red, 10) }
        #expect(red > 20)
        #expect(bmp.at(at.x + 7, at.y).near(Ink.white, 40))
        #expect(bmp.at(at.x + 7, at.y + 40).clear)
    }

    @Test func captionGoesBesideItsShape() {
        let d = cmd(.box) { $0.label = "Name" }
        let it = item(d, rect: CGRect(x: 20, y: 40, width: 60, height: 40))
        let bmp = render([it])
        let pill = DrawLayout.labelRect("Name", icon: nil, at: DrawLayout.labelAnchor(for: it, bounds: Self.canvas))
        #expect(pill.minX > 80)
        #expect(bmp.at(pill.maxX - 5, pill.midY).near(Ink.primary))
    }

    @Test func noteCardIsDarkWithAccentBarAndConnector() {
        let d = cmd(.card) { $0.text = "Pick a free address." }
        let it = item(d, anchor: CGPoint(x: 40, y: 60))
        let bounds = CGRect(x: 0, y: 0, width: 600, height: 400)
        let card = DrawLayout.cardRect(for: it, bounds: bounds)
        let bmp = render([it], bounds: bounds, scale: 2)
        let body = bmp.at(card.maxX - 8, card.maxY - 8)
        #expect(body.near(RGBA(hex: DrawColor.card, a: Int(0.97 * 255)), 3), "\(body)")
        #expect(bmp.at(card.minX + 6.5, card.midY).near(Ink.primary))
        // Header and body text are drawn (light on dark).
        let light = bmp.count(in: card.insetBy(dx: 14, dy: 10)) { $0.r > 150 && $0.g > 150 && $0.b > 150 }
        #expect(light > 30)
        // Nothing far from the card.
        #expect(bmp.at(590, 390).clear)
    }

    @Test func answerWithoutPlaceGoesToTheDisplaysTopRight() {
        let d = cmd(.answer) { $0.text = "# Steps\n1. Open Settings\n2. Click **Network**\n- done" }
        let bounds = CGRect(x: -1920, y: -98, width: 1920, height: 1080)
        let it = item(d, anchor: CGPoint(x: -960, y: 442))
        #expect(DrawLayout.isFreeAnswer(it))
        let card = DrawLayout.cardRect(for: it, bounds: bounds)
        #expect(card.maxX == bounds.maxX - 16)
        #expect(card.minY == bounds.minY + 40)
        let bmp = render([it], bounds: bounds)
        #expect(bmp.at(card.maxX - 10, card.maxY - 6).near(RGBA(hex: DrawColor.card, a: Int(0.97 * 255)), 3))
        #expect(bmp.at(bounds.minX + 10, bounds.maxY - 10).clear)
    }

    @Test func drawOnProgressShowsPartOfTheStrokeUnlessReduceMotion() {
        let it = item(cmd(.line), points: [CGPoint(x: 20, y: 80), CGPoint(x: 180, y: 80)], start: 0)
        // u = 0.2 of 0.45 s: ease-out 1 - 0.8^3 = 0.488 of the way.
        let t = 0.09
        let part = render([it], at: t)
        #expect(part.at(60, 80).a > 0)
        #expect(part.at(150, 80).clear)
        let reduced = render([it], at: t, reduce: true)
        #expect(reduced.at(150, 80).a > 0)
    }

    @Test func fadingDrawingsGetFainterThenVanish() {
        let it = item(cmd(.box), rect: CGRect(x: 20, y: 20, width: 100, height: 60), start: 0)
        let half = render([it], at: it.until + DrawItem.fadeOut / 2)
        let a = half.at(70, 20).a
        #expect(a > 100 && a < 155, "alpha \(a)")
        #expect(render([it], at: it.until + DrawItem.fadeOut + 0.01).at(70, 20).clear)
    }

    @Test func modelColoursOverrideTheDefaults() {
        let d = cmd(.box) { $0.color = "red" }
        let bmp = render([item(d, rect: CGRect(x: 20, y: 20, width: 100, height: 60))])
        #expect(bmp.at(70, 20).near(Ink.red))
        let hex = cmd(.circle) { $0.color = "#00ff00" }
        let g = render([item(hex, rect: CGRect(x: 40, y: 20, width: 80, height: 80))])
        #expect(g.at(80, 20).near(RGBA(0, 255, 0)))
    }

    @Test func pointerTipSitsOnTheTargetAndPulsesForAClick() {
        let p = DrawPointer(from: CGPoint(x: 10, y: 10).screen, to: CGPoint(x: 100, y: 80).screen, label: nil, purpose: .click, start: 0)
        // Mid-glide with Reduce Motion: already there.
        let k = Double(DrawStyle.pointerSize) / 74
        let inWing = CGPoint(x: 100 + (45 - 19.09) * k, y: 80 + (35 - 19.09) * k)
        let reduced = render([], pointer: p, at: 0.1, reduce: true, scale: 2)
        let px = reduced.at(inWing.x, inWing.y)
        #expect(px.a == 255 && px.b > 150 && px.b > px.r, "\(px)")
        // Without it, the pointer is still on its way at 0.1 s.
        let moving = render([], pointer: p, at: 0.1, scale: 2)
        #expect(!moving.at(inWing.x, inWing.y).near(px, 8))
        // The pulse ring around the tip after arriving.
        let ring = render([], pointer: p, at: DrawPointer.glide + 0.2, scale: 2)
        let r = 6 + 18 * 0.4
        let ringPx = ring.at(100 - r, 80)
        #expect(ringPx.a > 60 && ringPx.b > ringPx.r, "\(ringPx)")
    }

    @Test func shapesOnAnotherDisplayDrawAtTheirLocalPosition() {
        // A display left of the main one: global x is negative.
        let bounds = CGRect(x: -1920, y: -98, width: 1920, height: 1080)
        let it = item(cmd(.box), rect: CGRect(x: -1900, y: 0, width: 100, height: 50))
        let bmp = render([it], bounds: bounds)
        #expect(bmp.at(-1850, 0).near(Ink.primary))
        // Pixel (70, 98) of that panel.
        let local = bmp.bytes[(98 * bmp.width + 70) * 4 + 3]
        #expect(local == 255)
    }
}

extension CGPoint {
    var screen: ScreenPoint { ScreenPoint(x: x, y: y) }
}
