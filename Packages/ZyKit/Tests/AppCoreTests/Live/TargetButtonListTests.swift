import Foundation
import Testing

@testable import AppCore

/// "The second result" when the results are push buttons (a native list),
/// not rows or links: the column of buttons under a caption that says
/// results, and nothing when more than one column could be meant.
@Suite struct TargetButtonListTests {
    typealias F = TargetFixtures

    /// A search window with a tab row, the field and its button, a status
    /// line, four results as buttons, and a contact column beside it.
    static func screen(caption: String?, chinese: Bool = false) -> ElementTable {
        var items: [UIElementInfo] = []
        for (i, name) in (chinese ? ["搜索", "表单", "控件"] : ["Search", "Form", "Controls"]).enumerated() {
            items.append(F.el(1 + i, "AXButton", title: name, 20 + i * 110, 20, 100, 28))
        }
        items.append(F.el(10, "AXTextField", placeholder: chinese ? "搜索" : "Search", 20, 110, 300, 28))
        items.append(F.el(11, "AXButton", title: chinese ? "搜索" : "Search", 330, 110, 90, 28))
        if let caption { items.append(F.el(12, "AXStaticText", value: caption, 20, 150, 400, 20)) }
        for (i, t) in ["Jevons Paradox", "Jevgeni Kuznetsov", "Jever Brewery", "Jevnaker Glassworks"].enumerated() {
            items.append(F.el(20 + i, "AXButton", title: t, 20, 180 + i * 30, 120 + i * 20, 24))
        }
        for i in 0..<3 { items.append(F.el(30 + i, "AXButton", title: "张伟 \(i)", 850, 60 + i * 34, 150, 28)) }
        return F.table("buttons", items)
    }

    @Test func theColumnUnderTheResultsCaptionIsTheResultList() {
        let en = Self.screen(caption: "Results for “Jev”: 4")
        #expect(TargetMatcher.match("second result", in: en)?.element.id == 21)
        #expect(TargetMatcher.match("the first result", in: en)?.element.id == 20)
        #expect(TargetMatcher.match("last result", in: en)?.element.id == 23)
        let zh = Self.screen(caption: "“Jev”的结果：4 个", chinese: true)
        #expect(TargetMatcher.match("第二个结果", in: zh)?.element.id == 21)
        #expect(TargetMatcher.match("第一个结果", in: zh)?.element.id == 20)
    }

    @Test func withoutACaptionTwoColumnsAreNotGuessedBetween() {
        let none = Self.screen(caption: nil)
        #expect(TargetMatcher.match("second result", in: none) == nil)
        // Past the end of the list: nothing.
        #expect(TargetMatcher.match("ninth result", in: Self.screen(caption: "Results for “Jev”: 4")) == nil)
    }

    @Test func aLoneColumnOfOtherButtonsIsNotTheResults() {
        // Before any search ran: the only column is a chat's contacts.
        let contacts = F.table(
            "contacts", (0..<3).map { F.el($0 + 1, "AXButton", title: "张伟 \($0)", 850, 60 + $0 * 34, 150, 28) })
        #expect(TargetMatcher.match("first result", in: contacts) == nil)
        #expect(TargetMatcher.match("第一个结果", in: contacts) == nil)
        #expect(TargetMatcher.match("第一个搜索结果", in: contacts) == nil)
        // A plain position in the one list still finds it.
        #expect(TargetMatcher.match("second entry", in: contacts)?.element.id == 2)
        #expect(TargetMatcher.match("第二项", in: contacts)?.element.id == 2)
    }

    @Test func aRowOfTabsIsNeverTakenForResults() {
        let tabsOnly = F.table(
            "tabs", (0..<4).map { F.el($0 + 1, "AXButton", title: "Tab \($0)", 20 + $0 * 110, 20, 100, 28) })
        #expect(TargetMatcher.match("second result", in: tabsOnly) == nil)
    }

    @Test func theSearchButtonBesideTheFieldIsNotTheSearchTab() {
        // The button's identifier names it a button (as FixtureApp's does).
        var items = Self.screen(caption: nil, chinese: true).ordered
        items = items.map { e in
            guard e.id == 11 else { return e }
            return UIElementInfo(id: 11, role: "AXButton", title: "搜索", identifier: "search-button", rect: e.rect)
        }
        let table = F.table("search-button", items)
        #expect(TargetMatcher.match("搜索按钮", in: table)?.element.id == 11)
        #expect(TargetMatcher.match("Search button", in: table)?.element.id == 11)
    }
}
