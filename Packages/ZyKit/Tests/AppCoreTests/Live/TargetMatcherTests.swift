import Foundation
import Testing

@testable import AppCore

/// Finding what a description names in an element table, without a model.
@Suite struct TargetMatcherTests {
    /// Runs the cases and reports the accuracy; returns the misses.
    static func run(_ cases: [TargetFixtures.Case], language: String) -> [String] {
        var misses: [String] = []
        for c in cases {
            let got = TargetMatcher.match(c.description, in: c.table)?.element.id
            if got != c.expected {
                misses.append("\(c.table.id) \"\(c.description)\": expected \(c.expected.map(String.init) ?? "none"), got \(got.map(String.init) ?? "none")")
            }
        }
        let hits = cases.count - misses.count
        let percent = Double(hits) / Double(cases.count) * 100
        print("live target accuracy (\(language)): \(hits)/\(cases.count) = \(String(format: "%.1f", percent))%")
        for m in misses { print("  miss: \(m)") }
        return misses
    }

    @Test func thirtyEnglishDescriptionsFindTheirElements() {
        #expect(TargetFixtures.english.count == 30)
        let misses = Self.run(TargetFixtures.english, language: "English")
        // At least 90% must hit; every miss is listed above.
        #expect(misses.count <= 3, "\(misses)")
    }

    @Test func thirtyChineseDescriptionsFindTheirElements() {
        #expect(TargetFixtures.chinese.count == 30)
        let misses = Self.run(TargetFixtures.chinese, language: "Chinese")
        #expect(misses.count <= 3, "\(misses)")
    }

    @Test func englishWordsBecomeRolesOrdinalsAndContent() {
        let q = TargetQuery("the second search result")
        #expect(q.ordinal == 2)
        #expect(q.roles == TargetWords.itemRoles)
        #expect(q.words.isEmpty)

        let field = TargetQuery("the search field")
        #expect(field.words == ["search"])
        #expect(field.roles == TargetWords.textRoles)

        let check = TargetQuery("check box")
        #expect(check.roles == ["AXCheckBox"])
        #expect(TargetQuery("Last Row").ordinal == -1)
        #expect(TargetQuery("Results").roles == TargetWords.itemRoles)
    }

    @Test func chineseIsCutAtRoleOrdinalAndFillerWords() {
        let q = TargetQuery("第二个结果")
        #expect(q.ordinal == 2)
        #expect(q.roles == TargetWords.itemRoles)
        #expect(q.words.isEmpty)

        let b = TargetQuery("点击发送按钮")
        #expect(b.words == ["发送"])
        #expect(b.roles == TargetWords.buttonRoles)

        #expect(TargetQuery("第10个").ordinal == 10)
        #expect(TargetQuery("第十二条").ordinal == 12)
        #expect(TargetQuery("倒数第一个").ordinal == -1)
        #expect(TargetQuery("倒数第二个").ordinal == -2)
        #expect(TargetQuery("最后一个").ordinal == -1)
        #expect(TargetQuery("张伟（设计）").words == ["张伟", "设计"])
        // A name that ends in a role character stays whole.
        #expect(TargetQuery("侧边栏").words == ["侧边栏"])
        #expect(TargetQuery("侧边栏").roles == nil)
        // Mixed: English and Chinese words together.
        let mixed = TargetQuery("Chrome的地址栏")
        #expect(mixed.words == ["chrome", "地址"])
        #expect(mixed.roles == TargetWords.textRoles)
    }

    @Test func fullWidthAndCaseAreFolded() {
        #expect(TargetQuery("ＳＥＮＤ　Button").words == ["send"])
    }

    @Test func anElementWithoutSizeIsNeverFound() {
        let t = TargetFixtures.table(
            "t", [TargetFixtures.el(1, "AXButton", title: "Send", 10, 10, 0, 0)])
        #expect(TargetMatcher.match("Send", in: t) == nil)
    }

    @Test func aDialogElementWinsATieWithTheOneBehindIt() {
        let m = TargetMatcher.match("Cancel", in: TargetFixtures.settingsEnglish)
        #expect(m?.element.id == 9)
        #expect(m?.element.layer == .sheet)
    }

    @Test func anOrdinalPastTheEndFindsNothing() {
        #expect(TargetMatcher.match("the ninth result", in: TargetFixtures.searchEnglish) == nil)
        #expect(TargetMatcher.match("第九个结果", in: TargetFixtures.searchChinese) == nil)
    }

    @Test func aPartOfAChineseNameCountsByTheShareItCovers() {
        // "发送消息" covers "发送" by half: with the button role, enough.
        #expect(TargetMatcher.match("发送消息按钮", in: TargetFixtures.chatChinese)?.element.id == 13)
        // Without any shared run of two characters there is no match.
        #expect(TargetMatcher.match("转账", in: TargetFixtures.chatChinese) == nil)
    }

    @Test func theModelIsToldTheRoleAndNameNeverTheValue() {
        let field = TargetFixtures.searchEnglish[2]!
        #expect(TargetMatcher.describe(field) == "searchfield \"Search\"")
        #expect(!TargetMatcher.describe(field).contains("Jev"))
        let row = TargetFixtures.chatChinese[3]!
        #expect(TargetMatcher.describe(row) == "row \"张伟\"")
    }
}
