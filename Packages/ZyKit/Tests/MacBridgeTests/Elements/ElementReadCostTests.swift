import AppCore
import CoreGraphics
import Foundation
import MacBridge
import Testing

/// The reader's own cost for a busy window, without the accessibility round
/// trips (a fake tree answers at once). The live time against real windows
/// is measured by `ElementReadEndToEndTests`.
@Suite struct ElementReadCostTests {
    typealias F = WalkFixtures

    /// Laid out like the live probe window: 12 labels, a text field, a
    /// password field, a search field, a disabled button and 180 small
    /// buttons in a grid, each button in its own group as AppKit nests them.
    static func busyWindowApp() -> FakeNode {
        let labels = (0..<12).map { F.text("Note \($0 + 1)", x: Double(10 + $0 * 78), y: 10) }
        let name = FakeNode("AXTextField", identifier: "probe-name", placeholder: "Name", value: "Jev",
                            frame: CGRect(x: 10, y: 44, width: 220, height: 24))
        let secret = FakeNode("AXTextField", subrole: "AXSecureTextField", identifier: "probe-secret", value: "hunter2",
                              frame: CGRect(x: 240, y: 44, width: 220, height: 24))
        let search = FakeNode("AXTextField", subrole: "AXSearchField", identifier: "probe-search",
                              frame: CGRect(x: 470, y: 44, width: 220, height: 24))
        let disabled = FakeNode("AXButton", title: "Disabled action", enabled: false, frame: CGRect(x: 700, y: 44, width: 160, height: 24))
        let buttons = (0..<180).map { i -> FakeNode in
            let frame = CGRect(x: Double(10 + (i % 12) * 78), y: Double(78 + (i / 12) * 26), width: 74, height: 24)
            return FakeNode("AXGroup", frame: frame, children: [FakeNode("AXButton", title: "Item \(i + 1)", frame: frame)])
        }
        return FakeNode.app([FakeNode.window(labels + [name, secret, search, disabled] + buttons, title: "Element probe")])
    }

    @Test func aBusyWindowIsTurnedInto150ElementsQuickly() throws {
        let app = Self.busyWindowApp()
        var maker = ElementTableMaker<FakeNode>()
        var seconds: [Double] = []
        var last: ElementTable?
        var visited = 0
        for seq in 1...20 {
            let start = ContinuousClock.now
            let walk = ElementWalk.collect(root: app, mapping: F.mapping, now: { 0 })
            let (table, _) = try maker.make(walk.found, cut: walk.stop != nil, frameSeq: UInt32(seq), mapping: F.mapping, pid: 42)
            let d = ContinuousClock.now - start
            seconds.append(Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18)
            last = table
            visited = walk.visited
        }
        let table = try #require(last)
        #expect(table.count == 150)
        #expect(table.truncated)
        let listed = table.ordered
        // Enabled controls first; the disabled button and the labels do not make the cut.
        #expect(listed.allSatisfy { ElementWalk.actionable.contains($0.role) && $0.enabled })
        #expect(listed.prefix(3).map(\.identifier) == ["probe-name", "probe-search", nil])
        #expect(!listed.contains { $0.identifier == "probe-secret" || $0.value == "hunter2" })
        let sorted = seconds.sorted()
        let median = sorted[sorted.count / 2] * 1000
        print(
            "MEASURE element table from a fake busy window (no accessibility round trips): \(table.count) listed of \(visited) visited, median \(String(format: "%.2f", median)) ms"
        )
        #expect(median < 200)
    }
}
