import Foundation
import Testing

@testable import AppCore

/// Where the indicator pointer shows a background action: the clicked
/// place, or the centre of the pressed element, in global points.
@Suite struct ClickMarkTests {
    typealias F = OverlayMarkTests

    func command(_ text: String) throws -> Command {
        try #require(CommandParser.parse(text, width: 1280, height: 800, elements: F.table)?.parsed).command
    }

    @Test func aClickShowsWhereItLandsOnTheDisplayItWasPlannedOn() throws {
        let g = F.mapping.toGlobal(100, 200)
        #expect(ClickMark.point(of: try command("click 100 200"), frame: F.frame(), table: nil) == ScreenPoint(x: g.x, y: g.y))
        #expect(ClickMark.point(of: try command("double 100 200"), frame: F.frame(), table: nil) == ScreenPoint(x: g.x, y: g.y))
        // On the display left of the main one: negative x.
        #expect((ClickMark.point(of: try command("click 100 200"), frame: F.frame(), table: nil)?.x ?? 0) < 0)
    }

    @Test func anElementActionShowsTheElementsCentre() throws {
        let centre = ScreenPoint(x: -1440 + 704 * 1.125, y: 416 * 1.125)
        for text in ["press #4", "focus #4", #"type #4 "x""#] {
            #expect(ClickMark.point(of: try command(text), frame: F.frame(), table: F.table) == centre, "\(text)")
        }
    }

    @Test func nothingIsShownWithoutAPlace() throws {
        // Keys and typing into the focus land nowhere in particular.
        for text in ["press return", #"type "hello""#, "wait 100", "scroll 10 10 0 3"] {
            #expect(ClickMark.point(of: try command(text), frame: F.frame(), table: F.table) == nil, "\(text)")
        }
        // No frame, or an element from another table.
        #expect(ClickMark.point(of: try command("click 100 200"), frame: nil, table: nil) == nil)
        let other = ElementTable(id: "other", frameSeq: 8, items: F.table.items, truncated: false, width: 1280, height: 800)
        #expect(ClickMark.point(of: try command("press #4"), frame: F.frame(), table: other) == nil)
    }
}
