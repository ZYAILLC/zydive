import AppCore
import CoreGraphics
import Foundation
import MacBridge
import Testing

@Suite struct ElementTableMakerTests {
    typealias F = WalkFixtures

    /// 200 static texts on top, 300 buttons below, a sheet with two buttons.
    static func busyApp() -> FakeNode {
        let texts = (0..<200).map { (i: Int) -> FakeNode in
            let x = Double(10 + (i % 10) * 90)
            let y = Double(10 + i / 10 * 17)
            return F.text("Note \(i)", x: x, y: y)
        }
        let buttons = (0..<300).map { (i: Int) -> FakeNode in
            let x = Double(10 + (i % 12) * 80)
            let y = Double(400 + i / 12 * 15)
            return F.button("Item \(i)", x: x, y: y, enabled: i % 50 != 7)
        }
        let sheet = FakeNode(
            "AXSheet", frame: CGRect(x: 300, y: 300, width: 300, height: 100),
            children: [F.button("Confirm", x: 320, y: 360), F.button("Cancel", x: 420, y: 360)])
        return FakeNode.app([FakeNode.window(texts + buttons + [sheet])])
    }

    static func table(
        _ maker: inout ElementTableMaker<FakeNode>, _ app: FakeNode, seq: UInt32, pid: pid_t = 42
    ) throws -> (table: ElementTable, unchanged: Bool) {
        let walk = F.walk(app)
        return try maker.make(walk.found, cut: walk.stop != nil, frameSeq: seq, mapping: F.mapping, pid: pid)
    }

    @Test func listsAtMost150WithOpenContainersThenActionableFirst() throws {
        var maker = ElementTableMaker<FakeNode>()
        let (table, unchanged) = try Self.table(&maker, Self.busyApp(), seq: 1)
        #expect(!unchanged)
        #expect(table.count == 150)
        #expect(table.truncated)
        let listed = table.ordered
        #expect(listed.map(\.id) == Array(1...150))
        #expect(listed.prefix(2).map(\.title) == ["Confirm", "Cancel"])
        #expect(listed.prefix(2).allSatisfy { $0.layer == .sheet })
        // The collect cap (450) stopped the walk inside the buttons; every
        // listed element after the sheet is an enabled button: they outrank
        // the 200 notes above them and the disabled buttons.
        #expect(listed.dropFirst(2).allSatisfy { $0.role == "AXButton" && $0.enabled })
        #expect(!listed.contains { $0.role == "AXStaticText" })
        #expect(table.width == 1000 && table.height == 800 && table.frameSeq == 1)
    }

    @Test func idsGoUpWhenTheTableChangesAndStayWhenItDoesNot() throws {
        var maker = ElementTableMaker<FakeNode>()
        let window = FakeNode.window([F.button("Send", y: 100)])
        let app = FakeNode.app([window])
        let first = try Self.table(&maker, app, seq: 1)
        #expect(first.table.id == "e1" && !first.unchanged)

        let same = try Self.table(&maker, app, seq: 2)
        #expect(same.table.id == "e1" && same.unchanged && same.table.frameSeq == 2)

        window.add([F.button("Cancel", y: 200)])
        let changed = try Self.table(&maker, app, seq: 3)
        #expect(changed.table.id == "e2" && !changed.unchanged && changed.table.count == 2)

        // Another process listing the same elements is a new table.
        let other = try Self.table(&maker, app, seq: 4, pid: 43)
        #expect(other.table.id == "e3" && !other.unchanged)

        maker.forgetLast()
        let reread = try Self.table(&maker, app, seq: 5, pid: 43)
        #expect(reread.table.id == "e4" && !reread.unchanged)

        maker.reset()
        let afterReset = try Self.table(&maker, app, seq: 6, pid: 43)
        #expect(afterReset.table.id == "e5")
        #expect(maker.entry(table: "e4", n: 1) == nil)
    }

    @Test func theHandlesOfTheLast8TablesAreKept() throws {
        var maker = ElementTableMaker<FakeNode>()
        let window = FakeNode.window([])
        let app = FakeNode.app([window])
        var nodes: [FakeNode] = []
        for i in 1...10 {
            let b = F.button("Button \(i)", y: Double(10 * i))
            nodes.append(b)
            window.add([b])
            let t = try Self.table(&maker, app, seq: UInt32(i))
            #expect(t.table.id == "e\(i)")
        }
        #expect(maker.tableIDs == (3...10).map { "e\($0)" })
        #expect(maker.entry(table: "e1", n: 1) == nil)
        #expect(maker.entry(table: "e2", n: 1) == nil)
        // A command written against table e3 still finds its element.
        let e3 = try #require(maker.entry(table: "e3", n: 3))
        #expect(e3.ref.node === nodes[2])
        #expect(e3.info.title == "Button 3")
        #expect(maker.entry(table: "e10", n: 11) == nil)
    }

    @Test func anUnchangedTableActsOnTheElementsJustRead() throws {
        // The app rebuilt its view: new elements, same names and places.
        var maker = ElementTableMaker<FakeNode>()
        let old = F.button("Send", y: 100)
        let first = try Self.table(&maker, FakeNode.app([FakeNode.window([old])]), seq: 1)
        let rebuilt = F.button("Send", y: 100)
        let second = try Self.table(&maker, FakeNode.app([FakeNode.window([rebuilt])]), seq: 2)
        #expect(second.unchanged && second.table.id == first.table.id)
        #expect(maker.tableIDs == [first.table.id])
        #expect(maker.entry(table: first.table.id, n: 1)?.ref.node === rebuilt)
    }

    @Test func theTableTextIsCleanedAndEntriesMatchIt() throws {
        var maker = ElementTableMaker<FakeNode>()
        let sneaky = F.button("Se\u{200B}nd\nnow", y: 100)
        let (table, _) = try Self.table(&maker, FakeNode.app([FakeNode.window([sneaky])]), seq: 1)
        #expect(table[1]?.title == "Send now")
        #expect(maker.entry(table: table.id, n: 1)?.info == table[1])
        #expect(maker.entry(table: table.id, n: 1)?.actionable == true)
    }
}

@Suite struct ManualAccessibilityLedgerTests {
    let chrome = TargetProcess(pid: 500, startedAt: Date(timeIntervalSince1970: 1000), bundleID: "com.google.Chrome")

    @Test func chromiumBrowsersAndElectronAppsAreAsked() {
        #expect(ManualAccessibilityLedger.wants(bundleID: "com.google.Chrome", electron: false))
        #expect(ManualAccessibilityLedger.wants(bundleID: "com.microsoft.edgemac", electron: false))
        #expect(ManualAccessibilityLedger.wants(bundleID: "md.obsidian", electron: true))
        #expect(!ManualAccessibilityLedger.wants(bundleID: "com.apple.Safari", electron: false))
        #expect(!ManualAccessibilityLedger.wants(bundleID: nil, electron: false))
    }

    @Test func eachProcessIsAskedOnceAndOnlyFlipsAreSetBack() {
        var ledger = ManualAccessibilityLedger()
        #expect(ledger.due(chrome, now: 0))
        let changed = ledger.record(chrome, .flipped, now: 0)
        #expect(changed)
        #expect(!ledger.due(chrome, now: 100))
        #expect(ledger.flipped == [chrome])

        let electron = TargetProcess(pid: 600, startedAt: Date(timeIntervalSince1970: 1), bundleID: "md.obsidian")
        let changedAgain = ledger.record(electron, .alreadyOn, now: 0)
        #expect(!changedAgain)
        #expect(!ledger.due(electron, now: 0))
        #expect(ledger.flipped == [chrome])  // someone else turned it on: not ours to turn off
    }

    @Test func aFailedSetIsRetriedAfterTwoSeconds() {
        var ledger = ManualAccessibilityLedger()
        ledger.record(chrome, .failed, now: 10)
        #expect(!ledger.due(chrome, now: 11.9))
        #expect(ledger.due(chrome, now: 12))
        #expect(ledger.flipped.isEmpty)
    }

    @Test func aNewProcessUnderTheSamePidIsAskedAgain() {
        var ledger = ManualAccessibilityLedger()
        ledger.record(chrome, .flipped, now: 0)
        let reused = TargetProcess(pid: chrome.pid, startedAt: chrome.startedAt.addingTimeInterval(60), bundleID: "com.google.Chrome")
        #expect(ledger.due(reused, now: 1))
    }

    @Test func skippedAppsAreNotCheckedAgain() {
        var ledger = ManualAccessibilityLedger()
        let notes = TargetProcess(pid: 700, startedAt: Date(timeIntervalSince1970: 5), bundleID: "com.apple.Notes")
        ledger.skip(notes)
        #expect(!ledger.due(notes, now: 0))
    }

    @Test func turningOnReadsFirstAndNeverOverwritesAnExistingOn() {
        var sets = 0
        #expect(ManualAccessibilityLedger.turnOn(current: true, supported: true, set: { sets += 1; return true }) == .alreadyOn)
        #expect(sets == 0)
        #expect(ManualAccessibilityLedger.turnOn(current: false, supported: true, set: { sets += 1; return true }) == .flipped)
        #expect(ManualAccessibilityLedger.turnOn(current: nil, supported: true, set: { sets += 1; return false }) == .failed)
        #expect(sets == 2)
    }

    @Test func anAppWithoutTheAttributeIsNotAskedAgain() {
        var sets = 0
        #expect(ManualAccessibilityLedger.turnOn(current: nil, supported: false, set: { sets += 1; return true }) == .unsupported)
        #expect(sets == 0)
        var ledger = ManualAccessibilityLedger()
        ledger.record(chrome, .unsupported, now: 0)
        #expect(!ledger.due(chrome, now: 100))
        #expect(ledger.flipped.isEmpty)
    }
}
