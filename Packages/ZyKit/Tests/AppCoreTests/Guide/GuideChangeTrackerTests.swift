import Foundation
import TestSupport
import Testing

@testable import AppCore

/// When a change on screen counts as the user having done the step.
@Suite struct GuideChangeTrackerTests {
    static let app = AppRef(name: "System Settings", bundleID: "com.apple.systempreferences", pid: 300)

    static func frame(
        _ seq: UInt32, changed: PixelRect? = nil, front: AppRef? = app, windows: Int? = 1
    ) -> Frame {
        FakeScreen.frame(seq: seq, changed: changed, frontApp: front, windowCount: windows)
    }

    static func table(_ id: String, seq: UInt32, _ items: [UIElementInfo]) -> ElementTable {
        ElementTable(
            id: id, frameSeq: seq, items: Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) }), truncated: false,
            width: 1280, height: 800)
    }

    static func field(value: String?, x: Int = 700, enabled: Bool = true) -> UIElementInfo {
        UIElementInfo(
            id: 3, role: "AXTextField", title: "IP address", value: value, rect: PixelRect(x: x, y: 360, width: 190, height: 30),
            enabled: enabled)
    }

    @Test func anotherAppInFrontOrAWindowOpeningCounts() {
        let base = Self.frame(1)
        let t = GuideChangeTracker(base: base, table: Self.table("a", seq: 1, [Self.field(value: nil)]))
        #expect(t.observe(Self.frame(2, front: AppRef(name: "Finder", bundleID: "com.apple.finder", pid: 100))) == .frontApp)
        #expect(t.observe(Self.frame(2, windows: 2)) == .windows)
        #expect(t.observe(Self.frame(2, changed: PixelRect(x: 0, y: 0, width: 10, height: 10))) == nil)
        // Frames up to the base are not news.
        #expect(t.observe(Self.frame(1, windows: 3)) == nil)
    }

    @Test func elementFactsCountButPositionsDoNot() {
        let base = Self.frame(1)
        let t = GuideChangeTracker(base: base, table: Self.table("a", seq: 1, [Self.field(value: nil)]))
        #expect(t.observe(table: Self.table("b", seq: 2, [Self.field(value: "192.168.1.40")])) == .elements)
        #expect(t.observe(table: Self.table("b", seq: 2, [Self.field(value: nil, enabled: false)])) == .elements)
        #expect(t.observe(table: Self.table("b", seq: 2, [Self.field(value: nil), GuideModeTests.pane()[0]])) == .elements)
        // The window moved: same facts, new positions.
        #expect(t.observe(table: Self.table("b", seq: 2, [Self.field(value: nil, x: 300)])) == nil)
        // The base table itself, or a table read before the base frame.
        #expect(t.observe(table: Self.table("a", seq: 5, [Self.field(value: "x")])) == nil)
        #expect(t.observe(table: Self.table("c", seq: 1, [Self.field(value: "x")])) == nil)
        #expect(t.observe(table: nil) == nil)
    }

    @Test func withATableThePictureAloneNeverCounts() {
        let t = GuideChangeTracker(base: Self.frame(1), table: Self.table("a", seq: 1, [Self.field(value: nil)]))
        #expect(t.observe(Self.frame(2, changed: PixelRect(x: 0, y: 0, width: 1280, height: 800))) == nil)
    }

    @Test func withoutATableOnlyLargeChangesOutsideMovingAreasCount() {
        let video = PixelRect(x: 600, y: 300, width: 600, height: 400)
        let before = [Self.frame(1, changed: video), Self.frame(2, changed: video), Self.frame(3, changed: video)]
        let t = GuideChangeTracker(base: before[2], table: nil, before: before)
        // The video keeps playing: not a step.
        #expect(t.observe(Self.frame(4, changed: video)) == nil)
        #expect(t.observe(Self.frame(4, changed: PixelRect(x: 650, y: 350, width: 500, height: 300))) == nil)
        // The pointer, a caret, a hover: too small.
        #expect(t.observe(Self.frame(4, changed: PixelRect(x: 100, y: 100, width: 300, height: 200))) == nil)
        // An unknown change is not counted.
        #expect(t.observe(Self.frame(4, changed: nil)) == nil)
        // A pane switch.
        #expect(t.observe(Self.frame(4, changed: PixelRect(x: 200, y: 50, width: 1000, height: 700))) == .pixels)
    }

    @Test func aSingleLargeChangeBeforeTheWaitIsNotAMovingArea() {
        // The page had just loaded when the step was shown; the user's next
        // click repaints the same area. That is a step, not a video.
        let page = PixelRect(x: 0, y: 0, width: 1280, height: 700)
        let before = [Self.frame(1, changed: page)]
        let t = GuideChangeTracker(base: before[0], table: nil, before: before)
        #expect(t.observe(Self.frame(2, changed: page)) == .pixels)
    }

    @Test func aChangeMustStillShowOnceTheScreenSettles() {
        let base = Self.frame(1)
        let t = GuideChangeTracker(base: base, table: Self.table("a", seq: 1, [Self.field(value: nil)]))
        #expect(!t.stillShows(.windows, frame: Self.frame(5, windows: 1), table: nil))
        #expect(t.stillShows(.windows, frame: Self.frame(5, windows: 2), table: nil))
        #expect(!t.stillShows(.elements, frame: nil, table: Self.table("c", seq: 5, [Self.field(value: nil)])))
        #expect(t.stillShows(.elements, frame: nil, table: Self.table("c", seq: 5, [Self.field(value: "1.2.3.4")])))
        #expect(
            !t.stillShows(.frontApp, frame: Self.frame(5), table: nil),
            "the other app went away again")
    }
}
