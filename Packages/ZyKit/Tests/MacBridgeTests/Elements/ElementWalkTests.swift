import AppCore
import CoreGraphics
import Foundation
import MacBridge
import Testing

@Suite struct ElementWalkTests {
    typealias F = WalkFixtures

    @Test func passwordFieldsAndEverythingUnderThemAreNeverRead() throws {
        let hidden = FakeNode("AXStaticText", value: "inner-secret", frame: CGRect(x: 100, y: 100, width: 50, height: 14))
        let secure = FakeNode(
            "AXTextField", subrole: "AXSecureTextField", title: "Password", value: "hunter2",
            frame: CGRect(x: 100, y: 100, width: 200, height: 24), children: [hidden])
        let secureRole = FakeNode("AXSecureTextField", title: "PIN", value: "1234", frame: CGRect(x: 100, y: 140, width: 200, height: 24))
        let user = FakeNode("AXTextField", title: "User", value: "jev", frame: CGRect(x: 100, y: 60, width: 200, height: 24))
        let app = FakeNode.app([FakeNode.window([user, secure, secureRole])])

        let walk = F.walk(app)

        #expect(walk.found.map(\.info.title) == ["User"])
        #expect(secure.valueReads == 0 && secureRole.valueReads == 0)
        #expect(secure.detailReads == 0 && secureRole.detailReads == 0)
        // Nothing under the password field is visited at all.
        #expect(hidden.fieldReads == 0 && hidden.valueReads == 0)
        let everything = walk.found.flatMap { [$0.info.title, $0.info.value, $0.info.label] }.compactMap { $0 }
        #expect(!everything.contains { $0.contains("hunter2") || $0.contains("1234") || $0.contains("inner-secret") })
        #expect(walk.stop == nil)
    }

    @Test func aPasswordFieldInADialogLeavesNoTextInTheDialogContext() throws {
        let secure = FakeNode("AXTextField", subrole: "AXSecureTextField", value: "hunter2")
        let ok = F.button("OK", y: 300)
        let dialog = FakeNode.window([F.text("Enter your password", y: 200), secure, ok], title: "Sign in", subrole: "AXDialog")
        let app = FakeNode.app([dialog])

        let found = F.walk(app).found
        let okInfo = try #require(found.first { $0.info.title == "OK" }?.info)
        #expect(okInfo.dialog == "Sign in Enter your password")
        #expect(okInfo.layer == .dialog)
        #expect(secure.valueReads == 0)
    }

    @Test func openSheetsMenusAndPopoversComeFirstWithTheirLayer() {
        let behind = F.button("Behind", x: 10, y: 10)
        let sheetButton = F.button("Delete", x: 300, y: 300)
        let sheet = FakeNode(
            "AXSheet", title: "", frame: CGRect(x: 200, y: 200, width: 400, height: 200),
            children: [F.text("Delete “Report 12”? This cannot be undone.", x: 220, y: 220), sheetButton])
        let window = FakeNode.window([behind, sheet])
        let menuItem = FakeNode("AXMenuItem", title: "Copy", frame: CGRect(x: 600, y: 50, width: 100, height: 20))
        let menu = FakeNode("AXMenu", frame: CGRect(x: 600, y: 40, width: 120, height: 100), children: [menuItem])
        let app = FakeNode.app([window])
        app.add([menu])  // a context menu hangs off the application

        let walk = F.walk(app)
        let titles = walk.found.map { $0.info.title ?? $0.info.value ?? "" }
        // Every element of an open container is walked before anything behind it.
        #expect(titles.firstIndex(of: "Behind")! > titles.firstIndex(of: "Delete")!)
        #expect(titles.firstIndex(of: "Behind")! > titles.firstIndex(of: "Copy")!)
        let delete = walk.found.first { $0.info.title == "Delete" }!.info
        #expect(delete.layer == .sheet)
        #expect(delete.dialog == "Delete “Report 12”? This cannot be undone.")
        #expect(walk.found.first { $0.info.title == "Copy" }!.info.layer == .menu)
        #expect(walk.found.first { $0.info.title == "Behind" }!.info.layer == nil)
        // The sheet is walked once, not again from its window.
        #expect(walk.found.filter { $0.info.title == "Delete" }.count == 1)
    }

    @Test func anOpenMenuBarMenuIsListedButClosedMenusAreNot() {
        let open = FakeNode("AXMenuBarItem", title: "File", frame: CGRect(x: 40, y: 0, width: 40, height: 22))
        open.selected = true
        open.add([FakeNode("AXMenu", frame: CGRect(x: 40, y: 22, width: 200, height: 80), children: [
            FakeNode("AXMenuItem", title: "Save", frame: CGRect(x: 40, y: 30, width: 200, height: 20)),
        ])])
        let closed = FakeNode("AXMenuBarItem", title: "Edit", frame: CGRect(x: 80, y: 0, width: 40, height: 22))
        closed.add([FakeNode("AXMenu", frame: nil, children: [
            FakeNode("AXMenuItem", title: "Undo", frame: nil),
        ])])
        let app = FakeNode.app([FakeNode.window([F.button("Go", y: 300)])])
        app.menuBar = [open, closed]

        let titles = F.walk(app).found.compactMap(\.info.title)
        #expect(titles.first == "Save")
        #expect(!titles.contains("Undo"))
    }

    @Test func theNodeCapStopsTheWalk() {
        let many = (0..<5000).map { i in F.text("Line \(i)", x: 10, y: Double(10 + i % 700)) }
        let app = FakeNode.app([FakeNode.window(many)])
        var limits = ElementWalkLimits()
        limits.collect = 10_000
        let walk = F.walk(app, limits: limits)
        #expect(walk.stop == .nodeCap)
        #expect(walk.visited == 4000)
        #expect(walk.found.count < 4000)
    }

    @Test func theCollectCapStopsTheWalkAndSaysSo() {
        let app = FakeNode.app([FakeNode.window((0..<600).map { F.button("B\($0)", y: Double($0 % 700)) })])
        let walk = F.walk(app)
        #expect(walk.found.count == ElementTableBuilder.maxElements * 3)
        #expect(walk.stop == .collectCap)
    }

    @Test func aSlowAppIsCutOffByTheTimeBudget() {
        let app = FakeNode.app([FakeNode.window((0..<300).map { F.button("B\($0)", y: Double($0)) })])
        let clock = F.SteppingClock(step: 0.01)  // every node costs 10 ms
        let walk = ElementWalk.collect(root: app, mapping: F.mapping, limits: ElementWalkLimits(budget: 1.5), now: clock.now)
        #expect(walk.stop == .timeBudget)
        #expect(walk.visited < 160)
    }

    @Test func aHungAppStopsTheWalkAtOnce() {
        let app = FakeNode.app([FakeNode.window([F.button("A")])])
        app.hung = true
        let walk = F.walk(app)
        #expect(walk.stop == .notResponding)
        #expect(walk.found.isEmpty)
    }

    @Test func repeatedUnansweredReadsEndTheWalk() {
        let slow = (0..<10).map { i -> FakeNode in
            let b = F.button("Slow \(i)", y: Double(100 + i))
            b.hung = true
            return b
        }
        let after = F.button("After", y: 400)
        let app = FakeNode.app([FakeNode.window(slow + [after])])
        let walk = F.walk(app)
        #expect(walk.stop == .notResponding)
        #expect(walk.visited == 1 + 3)  // the window, then three unanswered buttons
        #expect(!walk.found.contains { $0.info.title == "After" })
    }

    @Test func searchFieldsAreReportedBySubroleOnly() {
        let search = FakeNode("AXTextField", subrole: "AXSearchField", placeholder: "Search")
        let email = FakeNode("AXTextField", placeholder: "Search mail", frame: CGRect(x: 10, y: 60, width: 200, height: 20))
        let found = F.walk(FakeNode.app([FakeNode.window([search, email])])).found
        #expect(found.map(\.info.role) == ["AXSearchField", "AXTextField"])
        #expect(ElementWalk.reportedRole(role: "AXTextArea", subrole: "AXSearchField") == "AXTextArea")
    }

    @Test func elementsOffTheDisplayOrTooSmallAreNotListed() {
        let off = FakeNode("AXButton", title: "Off", frame: CGRect(x: -100, y: 10, width: 50, height: 20))
        let below = FakeNode("AXButton", title: "Below", frame: CGRect(x: 10, y: 900, width: 50, height: 20))
        let tiny = FakeNode("AXButton", title: "Tiny", frame: CGRect(x: 10, y: 10, width: 1, height: 20))
        let edge = FakeNode("AXButton", title: "Edge", frame: CGRect(x: 980, y: 790, width: 50, height: 30))
        let found = F.walk(FakeNode.app([FakeNode.window([off, below, tiny, edge])])).found
        #expect(found.map(\.info.title) == ["Edge"])
        // Clipped to the display: 980..999, 790..799.
        #expect(found.first?.info.rect == PixelRect(x: 980, y: 790, width: 19, height: 9))
    }

    @Test func unnamedButtonsAreListedOnlyWithATooltipOrANamedAncestor() {
        let bare = FakeNode("AXButton", frame: CGRect(x: 10, y: 10, width: 20, height: 20))
        let tipped = FakeNode("AXButton", help: "Attach a file", frame: CGRect(x: 40, y: 10, width: 20, height: 20))
        let inGroup = FakeNode("AXButton", frame: CGRect(x: 70, y: 10, width: 20, height: 20))
        let group = FakeNode("AXGroup", label: "Toolbar actions", frame: CGRect(x: 60, y: 0, width: 100, height: 40), children: [inGroup])
        let found = F.walk(FakeNode.app([FakeNode.window([bare, tipped, group])])).found
        #expect(found.count == 2)
        #expect(found[0].info.help == "Attach a file" && found[0].info.ancestor == nil)
        #expect(found[1].info.ancestor == "Toolbar actions")
    }

    @Test func webContentAndToolbarAreMarked() {
        let address = FakeNode("AXTextField", label: "Address and search bar", frame: CGRect(x: 100, y: 40, width: 600, height: 24))
        let toolbar = FakeNode("AXToolbar", frame: CGRect(x: 0, y: 30, width: 1000, height: 40), children: [address])
        let pageButton = F.button("Buy now", y: 300)
        let web = FakeNode("AXWebArea", title: "Shop", frame: CGRect(x: 0, y: 80, width: 1000, height: 700), children: [pageButton])
        let found = F.walk(FakeNode.app([FakeNode.window([toolbar, web])])).found
        let a = found.first { $0.info.label == "Address and search bar" }!
        let b = found.first { $0.info.title == "Buy now" }!
        #expect(a.traits == ElementTraits(inWebArea: false, inToolbar: true))
        #expect(b.traits == ElementTraits(inWebArea: true, inToolbar: false))
    }

    @Test func onlyTheDialogOfAnotherAppIsReadNotItsWindows() {
        let mail = FakeNode.window([F.button("Reply", y: 100), F.text("Private message", y: 140)], title: "Inbox")
        let alert = FakeNode.window(
            [F.text("App wants to control this computer.", x: 320, y: 230), F.button("Allow", x: 320, y: 300)],
            title: "Allow access?", frame: CGRect(x: 300, y: 200, width: 300, height: 150), subrole: "AXSystemDialog")
        let app = FakeNode.app([mail, alert], pid: 77)
        let walk = F.walk(app, limits: .dialog, only: [.dialog])
        #expect(Set(walk.found.compactMap { $0.info.title ?? $0.info.value }) == ["App wants to control this computer.", "Allow"])
        #expect(walk.found.allSatisfy { $0.info.layer == .dialog })
    }

    @Test func snapshotsCarryTheRawRoleNamesAndGlobalFrame() {
        let field = FakeNode(
            "AXTextField", subrole: "AXSearchField", title: "", label: "Find", identifier: "find", placeholder: "Search",
            value: "typed", frame: CGRect(x: 12.5, y: 30, width: 200, height: 22))
        let w = F.walk(FakeNode.app([FakeNode.window([field])])).found[0]
        #expect(w.snapshot.role == "AXTextField")
        #expect(w.snapshot.name == "\u{1F}Find\u{1F}Search\u{1F}find")
        #expect(w.snapshot.frame == [12.5, 30, 200, 22])
        #expect(w.info.value == "typed")  // the value is listed, but never part of the name
    }
}
