import AppCore
import Foundation
import Testing

/// Checks on FixtureApp's sources that need no running app: its strings are
/// complete in English and Chinese, and its default log folder matches the
/// app's data folder.
@Suite struct FixtureAppSourceTests {
    /// The repository root, from this file's location.
    static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    static let fixture = root.appending(path: "FixtureApp")

    struct Entry {
        let comment: String?
        let values: [String: String]
    }

    static func catalog() throws -> [String: Entry] {
        let data = try Data(contentsOf: fixture.appending(path: "Resources/Fixture.xcstrings"))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["sourceLanguage"] as? String == "en")
        let strings = try #require(json["strings"] as? [String: [String: Any]])
        var out: [String: Entry] = [:]
        for (key, entry) in strings {
            var values: [String: String] = [:]
            for (language, localization) in entry["localizations"] as? [String: [String: Any]] ?? [:] {
                let unit = localization["stringUnit"] as? [String: Any]
                if unit?["state"] as? String == "translated", let value = unit?["value"] as? String {
                    values[language] = value
                }
            }
            out[key] = Entry(comment: entry["comment"] as? String, values: values)
        }
        return out
    }

    static func sources() throws -> String {
        let files = try FileManager.default.contentsOfDirectory(at: fixture, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        #expect(!files.isEmpty)
        return try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
    }

    /// printf placeholders by position: "%1$lld %2$@" -> [1: "d", 2: "@"].
    static func placeholders(_ text: String) -> [Int: String] {
        let regex = /%(?:(\d+)\$)?(?:ll|l)?([@dsf])/
        var out: [Int: String] = [:]
        var next = 0
        for match in text.matches(of: regex) {
            next += 1
            let index = match.1.flatMap { Int($0) } ?? next
            out[index] = String(match.2)
        }
        return out
    }

    @Test func everyStringHasACommentEnglishAndChineseWithMatchingPlaceholders() throws {
        let catalog = try Self.catalog()
        #expect(catalog.count > 50)
        for (key, entry) in catalog {
            #expect(!(entry.comment ?? "").isEmpty, "\(key) has no comment")
            let en = try #require(entry.values["en"], "\(key) has no English text")
            let zh = try #require(entry.values["zh-Hans"], "\(key) has no Chinese text")
            #expect(!en.isEmpty && !zh.isEmpty, "\(key) is empty")
            #expect(Self.placeholders(en) == Self.placeholders(zh), "\(key): placeholders differ")
        }
    }

    @Test func everyKeyTheSourcesLookUpExistsAndEveryKeyIsUsed() throws {
        let catalog = try Self.catalog()
        let source = try Self.sources()
        let looked = Set(source.matches(of: /\btrf?\("([a-z][A-Za-z0-9.]*)"/).map { String($0.1) })
        #expect(!looked.isEmpty)
        for key in looked { #expect(catalog[key] != nil, "\(key) is looked up but not in Fixture.xcstrings") }
        // Keys built at run time from a fixed prefix.
        let derived = ["section.", "language."]
        for key in catalog.keys where !derived.contains(where: key.hasPrefix) {
            #expect(source.contains("\"\(key)\""), "\(key) is never used")
        }
        // The derived ones cover exactly the sections and languages.
        let sections = Set(catalog.keys.filter { $0.hasPrefix("section.") })
        #expect(sections == ["search", "form", "controls", "list", "web", "canvas", "about"].map { "section.\($0)" }.asSet)
        #expect(catalog.keys.filter { $0.hasPrefix("language.") }.asSet == ["language.en", "language.zh-Hans"])
    }

    @Test func chineseIsReallyTranslated() throws {
        // Apart from names that stay the same in both languages, the
        // Chinese text must differ from the English one.
        let same: Set<String> = ["language.en", "language.zh-Hans", "chat.contact"]
        for (key, entry) in try Self.catalog() where !same.contains(key) {
            #expect(entry.values["en"] != entry.values["zh-Hans"], "\(key) is not translated")
        }
    }

    @Test func theDefaultLogFolderIsTheAppsDataFolder() throws {
        let data = try Data(contentsOf: Self.fixture.appending(path: "Info.plist"))
        let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(plist["ZYDataDirectoryName"] as? String == Brand.dataDirectoryName)
    }
}

extension Array where Element: Hashable {
    fileprivate var asSet: Set<Element> { Set(self) }
}
