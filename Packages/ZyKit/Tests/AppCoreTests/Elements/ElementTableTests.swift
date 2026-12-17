// Portions derived from Freefall (MIT). See NOTICE.
import Foundation
import Testing

@testable import AppCore

/// A 128x96 frame with a search field, two buttons and a label, as the
/// reader would number them.
enum SampleElements {
    static let w = 128, h = 96

    static let field = UIElementInfo(
        id: 1, role: "AXTextField", placeholder: "Search", identifier: "search-field",
        rect: PixelRect(x: 4, y: 10, width: 80, height: 16))
    static let search = UIElementInfo(
        id: 2, role: "AXButton", title: "Search", identifier: "search-button",
        rect: PixelRect(x: 90, y: 10, width: 30, height: 16))
    static let send = UIElementInfo(
        id: 3, role: "AXButton", title: "Send", identifier: "send-button", rect: PixelRect(x: 4, y: 60, width: 30, height: 16))
    static let result = UIElementInfo(
        id: 4, role: "AXStaticText", identifier: "result-label", value: "No search yet",
        rect: PixelRect(x: 4, y: 34, width: 80, height: 14))

    static func table(_ els: UIElementInfo..., id: String = "t1", seq: UInt32 = 17) throws -> ElementTable {
        try ElementTableBuilder.build(id: id, frameSeq: seq, width: w, height: h, elements: els)
    }

    static func payload(_ els: [[String: Any]], table: Any = "t1", seq: Any = 17, frame: Any = [128, 96]) -> [String: Any] {
        ["table": table, "frame_seq": seq, "frame": frame, "elements": els]
    }

    static var fieldPayload: [String: Any] {
        [
            "n": 1, "role": "AXTextField", "placeholder": "Search", "id": "search-field", "x": 4, "y": 10, "w": 80,
            "h": 16,
        ]
    }
}

@Suite struct ElementTableTests {
    typealias S = SampleElements

    @Test func elementLinesResolveAgainstTheTable() throws {
        let t = try S.table(S.field, S.search, S.send)
        let ref = { (n: Int) in ElementRef(number: n, table: "t1") }
        #expect(CommandParser.parse("press #2", width: S.w, height: S.h, elements: t)?.parsed?.command == .pressElement(ref(2)))
        let click = try #require(CommandParser.parse("click #3", width: S.w, height: S.h, elements: t)?.parsed)
        #expect(click.command == .pressElement(ref(3)) && click.canonical == "press #3" && click.asWritten == "click #3")
        let typed = try #require(
            CommandParser.parse(#"type #1 "Jev \"x\"\n""#, width: S.w, height: S.h, elements: t)?.parsed)
        #expect(typed.command == .typeElement(ref(1), text: "Jev \"x\"\n"))
        // The canonical line round-trips.
        #expect(CommandParser.parse(typed.canonical, width: S.w, height: S.h, elements: t)?.parsed?.command == typed.command)
        #expect(CommandParser.parse("focus #1", width: S.w, height: S.h, elements: t)?.parsed?.command == .focusElement(ref(1)))
    }

    @Test func elementLinesAreRefusedWithoutAUsableTable() throws {
        let t = try S.table(S.field, S.search.numbered(2, enabled: false))
        func reason(_ line: String, _ table: ElementTable?) -> String? {
            CommandParser.parse(line, width: S.w, height: S.h, elements: table)?.rejected?.reason
        }
        #expect(reason("press #2", nil)?.contains("no element table") == true)
        #expect(reason("press #9", t)?.contains("no element #9") == true)
        #expect(reason("press #2 left", t)?.contains("no options") == true)
        #expect(reason("type #1 Jev", t)?.contains("quoted text") == true)
        #expect(reason("focus 3", t)?.contains("needs #N") == true)
        #expect(reason("press #2", t)?.contains("disabled") == true)
        // Pixel lines are unchanged.
        #expect(CommandParser.parse(##"type "#1 hello""##, width: S.w, height: S.h, elements: t)?.parsed?.command == .type("#1 hello"))
    }

    @Test func onlyWhatTheFrameShowsIsListedAndTextIsCleaned() throws {
        let offFrame = UIElementInfo(id: 5, role: "AXMenuBarItem", title: "File", rect: PixelRect(x: 0, y: -30, width: 30, height: 20))
        let t = try S.table(S.field, offFrame, S.result)
        #expect(t.order == [1, 4])
        #expect(t[1]?.placeholder == "Search")
        let noisy = UIElementInfo(
            id: 1, role: "AXButton", title: "a\nb\u{0}c" + String(repeating: "z", count: 500), label: "Se\u{200B}nd",
            rect: PixelRect(x: 4, y: 10, width: 80, height: 16))
        let cleaned = try #require(try S.table(noisy)[1])
        #expect(cleaned.title?.contains("\n") == false && cleaned.title?.unicodeScalars.count == 200)
        #expect(cleaned.title?.hasPrefix("a b c") == true)
        // A zero-width space is removed, not spaced: the safety rules read "Send".
        #expect(cleaned.label == "Send")
        // A table read for a frame keeps the frame's size.
        #expect(t.fits(width: S.w, height: S.h) && !t.fits(width: 999, height: S.h))
    }

    @Test func malformedListsAreRefusedAsAWhole() {
        func error(_ p: [String: Any]) -> ElementTableError? {
            do throws(ElementTableError) {
                _ = try ElementTableBuilder.parse(p)
                return nil
            } catch { return error }
        }
        #expect(error(S.payload([S.fieldPayload], table: "")) == .invalidID)
        #expect(error(S.payload([S.fieldPayload], seq: -1)) == .invalidFrameSeq)
        #expect(error(S.payload([S.fieldPayload], seq: true)) == .invalidFrameSeq)
        #expect(error(S.payload([S.fieldPayload], frame: [0, 10])) == .invalidFrameSize)
        #expect(error(S.payload([S.fieldPayload], frame: [128.0, 96])) == .invalidFrameSize)
        #expect(error(S.payload([S.fieldPayload.merging(["n": "1"]) { $1 }])) == .invalidElement)
        #expect(error(S.payload([S.fieldPayload, S.fieldPayload])) == .invalidElement)  // the same number twice
        #expect(error(S.payload((1..<400).map { S.fieldPayload.merging(["n": $0]) { $1 } })) == .invalidList)
        #expect(throws: ElementTableError.invalidElement) {
            try ElementTableBuilder.build(
                id: "t", frameSeq: 1, width: 10, height: 10,
                elements: [UIElementInfo(id: 0, role: "AXButton", rect: PixelRect(x: 1, y: 1, width: 2, height: 2))])
        }
    }

    @Test func longListsAreCappedAndMarkedTruncated() throws {
        let many = try ElementTableBuilder.parse(S.payload((1..<200).map { S.fieldPayload.merging(["n": $0]) { $1 } }))
        #expect(many.count == ElementTableBuilder.maxElements && many.truncated)
        let exact = try ElementTableBuilder.parse(S.payload((1...150).map { S.fieldPayload.merging(["n": $0]) { $1 } }))
        #expect(exact.count == 150 && !exact.truncated)
        let flagged = try ElementTableBuilder.parse(S.payload([S.fieldPayload]).merging(["truncated": true]) { $1 })
        #expect(flagged.truncated)
    }

    @Test func promptLinesUseTheModelsCoordinates() throws {
        let t = try S.table(S.field, S.search, S.result, S.send.numbered(3, enabled: false))
        let lines = t.lines()
        #expect(lines[0] == #"#1 textfield "Search" @44,18"#)
        #expect(lines[2] == #"#4 statictext "result-label" = "No search yet" @44,41"#)
        #expect(lines[3] == #"#3 button "Send" (disabled) @19,68"#)
        #expect(t.lines(space: .norm1000)[1] == #"#2 button "Search" @820,188"#)
        #expect(t.lines(limit: 2).count == 2)
        #expect(t.stateText().contains(#"statictext "result-label" = "No search yet""#))
        let menu = try S.table(
            UIElementInfo(id: 1, role: "AXMenuItem", title: "Rename", layer: .menu, rect: PixelRect(x: 0, y: 0, width: 40, height: 10)))
        #expect(menu.lines() == [#"#1 menuitem "Rename" (in open menu) @20,5"#])
    }

    @Test func roleNames() {
        #expect(ElementTable.roleName("AXButton") == "button")
        #expect(ElementTable.roleName("AXTextField") == "textfield")
        #expect(ElementTable.roleName("Custom") == "custom")
        #expect(ElementTable.roleName("AX") == "element" && ElementTable.roleName("") == "element")
    }

    func snap(_ role: String = "AXButton", name: String = "Send", f: [Double] = [10, 20, 60, 24], enabled: Bool = true, pid: Int32 = 42)
        -> ElementSnapshot
    {
        ElementSnapshot(role: role, name: name, frame: f, enabled: enabled, pid: pid)
    }

    @Test func staleCheckComparesRoleNameAndFrame() {
        let then = snap()
        #expect(ElementCheck.changed(then, snap()) == nil)
        #expect(ElementCheck.changed(then, snap(f: [10.6, 20, 60, 24.4])) == nil)  // rounding
        #expect(ElementCheck.changed(then, snap(enabled: false)) == nil)  // reported separately
        #expect(ElementCheck.changed(then, nil) == "element gone")
        #expect(ElementCheck.changed(then, snap("AXStaticText")) == "role changed")
        #expect(ElementCheck.changed(then, snap(name: "Delete")) == "label changed")
        #expect(ElementCheck.changed(then, snap(f: [10, 60, 60, 24])) == "frame changed")
        #expect(ElementCheck.changed(then, snap(pid: 7)) == "element in another process")
        #expect(ElementCheck.changed(then, snap(f: [10, 20])) == "frame unknown")
    }

    func entry(_ role: String, _ x: Int, _ y: Int, actionable: Bool, enabled: Bool = true, ref: Int) -> ElementEntry<Int> {
        ElementEntry(
            info: UIElementInfo(id: 0, role: role, title: "t\(ref)", rect: PixelRect(x: x, y: y, width: 10, height: 10)),
            actionable: actionable, snapshot: snap(role, name: "t\(ref)", enabled: enabled), ref: ref)
    }

    @Test func tableListsActionableFirstInReadingOrderAndCaps() {
        let items = [
            entry("AXStaticText", 0, 0, actionable: false, ref: 1),
            entry("AXButton", 50, 100, actionable: true, ref: 2),
            entry("AXButton", 10, 100, actionable: true, ref: 3),
            entry("AXButton", 0, 0, actionable: true, enabled: false, ref: 4),
            entry("AXTextField", 0, 40, actionable: true, ref: 5),
        ]
        let (all, cut) = ElementOrdering.numbered(items)
        #expect(all.map(\.ref) == [5, 3, 2, 4, 1] && !cut)
        #expect(all.map(\.info.id) == [1, 2, 3, 4, 5])
        #expect(!all[3].info.enabled && all[0].info.enabled)
        let (few, cut2) = ElementOrdering.numbered(items, limit: 2)
        #expect(few.map(\.ref) == [5, 3] && cut2)
        #expect(ElementOrdering.sameTable(all, ElementOrdering.numbered(items).0))
        #expect(!ElementOrdering.sameTable(all, few))
    }

    @Test func refStoreKeepsTheLastTables() {
        var s = ElementRefStore<Int>(capacity: 2)
        let (t, _) = ElementOrdering.numbered([entry("AXButton", 0, 0, actionable: true, ref: 9)])
        let a = s.add(t), b = s.add(t), c = s.add(t)
        #expect(Set([a, b, c]).count == 3 && s.latest == c && s.order == [b, c])
        #expect(s.lookup(table: a, n: 1) == nil)  // evicted
        #expect(s.lookup(table: c, n: 1)?.ref == 9 && s.lookup(table: c, n: 2) == nil)
        s.removeAll()
        #expect(s.lookup(table: c, n: 1) == nil && s.latest == nil)
    }

    @Test func storeKeepsEightTablesForLateCommands() throws {
        var s = ElementStore()
        for i in 1...10 { s.put(try S.table(S.field, id: "e\(i)", seq: UInt32(i))) }
        #expect(s.tables.map(\.id) == (3...10).map { "e\($0)" })
        #expect(s.table(id: "e2") == nil && s.table(id: "e3")?.frameSeq == 3)
        #expect(s.latest?.id == "e10" && s.received == 10)
        #expect(s.forFrame(width: S.w, height: S.h)?.id == "e10" && s.forFrame(width: 999, height: S.h) == nil)
        s.clear()
        #expect(s.latest == nil && s.table(id: "e10") == nil)
    }

    @Test func anUnchangedTableHoldsForANewerFrame() throws {
        var s = ElementStore()
        s.put(try S.table(S.field, S.search, id: "t2", seq: 5))
        try s.receive(["table": "t2", "frame_seq": 8, "frame": [128, 96], "unchanged": true])
        #expect(s.latest?.frameSeq == 8 && s.latest?.id == "t2" && s.latest?[2] != nil && s.received == 2)
        // Not the newest table, another size, or an older frame: ignored.
        try s.receive(["table": "old", "frame_seq": 12, "frame": [128, 96], "unchanged": true])
        try s.receive(["table": "t2", "frame_seq": 12, "frame": [64, 96], "unchanged": true])
        #expect(s.latest?.frameSeq == 8 && s.received == 2)
        let olderFrame = s.markUnchanged(tableID: "t2", frameSeq: 3, width: S.w, height: S.h)
        #expect(olderFrame)
        #expect(s.latest?.frameSeq == 8)
        // A malformed full table changes nothing.
        #expect(throws: ElementTableError.invalidID) { try s.receive(S.payload([S.fieldPayload], table: 7)) }
        #expect(s.latest?.id == "t2" && s.received == 3)
    }
}
