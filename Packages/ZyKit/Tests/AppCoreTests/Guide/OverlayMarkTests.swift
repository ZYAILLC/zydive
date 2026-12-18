import Foundation
import TestSupport
import Testing

@testable import AppCore

/// Where guide marks go on screen: from the line the model wrote on a frame
/// to global points for the overlay.
@Suite struct OverlayMarkTests {
    /// A Retina display left of the main one: 1280x800 pixels for 1440x900 points at x -1440.
    static let mapping = Mapping(
        shotW: 1280, shotH: 800, display: DisplayGeometry(id: 2, x: -1440, y: 0, widthPt: 1440, heightPt: 900, scale: 2))

    static func frame() -> Frame {
        Frame(
            seq: 7, jpeg: Data(), width: 1280, height: 800, capturedAt: 0, mapping: mapping, changed: nil, windowCount: 1,
            frontApp: nil)
    }

    static let table = ElementTable(
        id: "t7", frameSeq: 7,
        items: [4: UIElementInfo(id: 4, role: "AXPopUpButton", title: "Configure IPv4", rect: PixelRect(x: 640, y: 400, width: 128, height: 32))],
        truncated: false, width: 1280, height: 800)

    func op(_ text: String, frame: Frame? = Self.frame(), table: ElementTable? = Self.table) throws -> DrawOp {
        let line = try #require(CommandParser.parse(text, width: 1280, height: 800, elements: Self.table)?.parsed)
        return DrawOp.shown(line, frame: frame, table: table, pid: 300)
    }

    @Test func anElementDrawingCarriesTheElementInPoints() throws {
        let op = try op(#"step 2 #4 "Choose Manually" keep"#)
        #expect(op.place?.element == PixelRect(x: 640, y: 400, width: 128, height: 32))
        #expect(op.place?.pid == 300)
        guard case .draw(let d, let mapping, let element, let pid) = OverlayMark(op) else {
            Issue.record("not a drawing")
            return
        }
        #expect(d.shape == .step && d.stepNumber == 2 && d.keep)
        #expect(mapping == Self.mapping)
        #expect(pid == 300)
        // 1440/1280 = 1.125 points per pixel, from x -1440.
        #expect(element == ScreenRect(x: -1440 + 640 * 1.125, y: 400 * 1.125, width: 128 * 1.125, height: 32 * 1.125))
    }

    @Test func pointingGoesToTheCentreOfThePlace() throws {
        guard case .point(let p, let label) = OverlayMark(try op(#"point #4 "Here""#)) else {
            Issue.record("not a point")
            return
        }
        #expect(p == ScreenPoint(x: -1440 + 704 * 1.125, y: 416 * 1.125))
        #expect(label == "Here")
        guard case .point(let q, _) = OverlayMark(try op("point 100 200")) else {
            Issue.record("not a point")
            return
        }
        let g = Self.mapping.toGlobal(100, 200)
        #expect(q == ScreenPoint(x: g.x, y: g.y))
    }

    @Test func withoutAPlaceOnlyWhatNeedsNoneIsShown() throws {
        #expect(OverlayMark(try op(#"box 10 10 50 50 "x""#, frame: nil)) == .none)
        #expect(OverlayMark(try op(#"point #4 "x""#, frame: nil)) == .none)
        // An element from another table has no place.
        let other = ElementTable(id: "t8", frameSeq: 8, items: Self.table.items, truncated: false, width: 1280, height: 800)
        #expect(OverlayMark(try op(#"box #4 "x""#, table: other)) == .none)
        // An answer card without coordinates is placed by the overlay.
        if case .draw(let d, _, _, _) = OverlayMark(try op(#"answer "Use Manually.""#, frame: nil)) {
            #expect(d.shape == .answer)
        } else {
            Issue.record("the answer card was dropped")
        }
        #expect(OverlayMark(try op("clear", frame: nil)) == .clear)
        // A line known only as text (an older sender) shows nothing.
        #expect(OverlayMark(DrawOp(line: "box 1 1 5 5")) == .none)
    }
}
