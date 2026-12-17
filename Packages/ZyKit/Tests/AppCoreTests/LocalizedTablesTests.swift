import AppCore
import Foundation
import TestSupport
import Testing

@Suite struct LocalizedTablesTests {
    func bundle() throws -> Bundle {
        let url = try Fixtures.url("l10n", in: .module)
        return try #require(Bundle(url: url))
    }

    @Test func defaultsToEnglishAndIgnoresSystemLanguageCodes() {
        #expect(AppLanguage(storedValue: nil) == .english)
        #expect(AppLanguage(storedValue: "zh-Hans") == .simplifiedChinese)
        // A system-style code such as "zh-Hans-CN" or "zh" is not a stored choice.
        #expect(AppLanguage(storedValue: "zh-Hans-CN") == .english)
        #expect(AppLanguage(storedValue: "zh") == .english)
    }

    @Test func readsTheChosenLanguageRegardlessOfSystemPreference() throws {
        let b = try bundle()
        let zh = LocalizedTables(bundle: b, language: .simplifiedChinese)
        let en = LocalizedTables(bundle: b, language: .english)
        #expect(zh.format("demo.greeting", table: "Demo", arguments: ["Ada"]) == "你好，Ada")
        #expect(en.format("demo.greeting", table: "Demo", arguments: ["Ada"]) == "Hello, Ada")
    }

    @Test func fallsBackToEnglishThenToTheKey() throws {
        let zh = LocalizedTables(bundle: try bundle(), language: .simplifiedChinese)
        #expect(zh.string("demo.englishOnly", table: "Demo") == "Only in English")
        #expect(zh.string("demo.nowhere", table: "Demo") == "demo.nowhere")
    }

    @Test func positionalPlaceholdersMayBeReordered() throws {
        let zh = LocalizedTables(bundle: try bundle(), language: .simplifiedChinese)
        #expect(zh.format("demo.order", table: "Demo", arguments: ["A", "B"]) == "先 B 后 A")
    }

    @Test func pluralVariantsFollowTheCount() throws {
        let en = LocalizedTables(bundle: try bundle(), language: .english)
        #expect(en.format("demo.files", table: "Demo", arguments: [1]) == "1 file")
        #expect(en.format("demo.files", table: "Demo", arguments: [3]) == "3 files")
        let zh = LocalizedTables(bundle: try bundle(), language: .simplifiedChinese)
        #expect(zh.format("demo.files", table: "Demo", arguments: [3]) == "3 个文件")
    }
}
