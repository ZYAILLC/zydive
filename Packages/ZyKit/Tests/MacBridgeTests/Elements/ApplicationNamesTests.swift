// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import Foundation
import MacBridge
import Testing

/// Installed-app names, on app bundles the tests write into a temporary
/// folder (metadata only, no executable). Nothing is launched.
@Suite struct ApplicationNamesTests {
    /// A language this Mac does not use, so the name exists only in another language.
    private func otherLocale() throws -> String {
        try #require(
            Locale.availableIdentifiers.sorted().first { $0.count == 2 && !Locale.preferredLanguages.contains($0) })
    }

    @discardableResult
    private func writeApp(
        in directory: URL, file: String = UUID().uuidString, id: String? = nil, name: String = UUID().uuidString,
        localized alias: String? = nil
    ) throws -> URL {
        let url = directory.appending(path: "\(file).app")
        let contents = url.appending(path: "Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info = [
            "CFBundleIdentifier": id ?? "example.\(UUID().uuidString)", "CFBundleName": name, "CFBundlePackageType": "APPL",
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appending(path: "Info.plist"))
        if let alias {
            let resources = contents.appending(path: "Resources/\(try otherLocale()).lproj")
            try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleDisplayName": alias], format: .xml, options: 0)
                .write(to: resources.appending(path: "InfoPlist.strings"))
        }
        return url
    }

    private func tempDir() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "app-names-\(UUID().uuidString)")
    }

    private func path(_ target: OpenTarget?) -> String? {
        guard case .app(let path) = target else { return nil }
        return URL(filePath: path).resolvingSymlinksInPath().path
    }

    private func real(_ url: URL) -> String { url.resolvingSymlinksInPath().path }

    @Test func exactLocalizedNameResolvesOnlyOneBundle() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let name = "Δ42 Tools"
        let first = try writeApp(in: dir, localized: name)
        let id = try #require(Bundle(url: first)?.bundleIdentifier)
        func resolve(_ query: String) -> OpenTarget? { ApplicationNames.installed(query, directories: [dir.path]) }
        #expect(path(resolve("  " + name.lowercased())) == real(first))
        #expect(resolve("Tools") == nil)
        #expect(resolve("CFBundleDisplayName") == nil)
        #expect(resolve("../" + name) == nil)
        #expect(resolve("~/" + name) == nil)
        #expect(resolve("   ") == nil)
        try writeApp(in: dir, localized: name)
        #expect(resolve(name) == nil)
        #expect(path(resolve(id)) == real(first))
    }

    /// An app's translated name never takes another app's file name, bundle
    /// identifier or Info.plist name: the bundle that really has it wins.
    @Test func localizedNameNeverMatchesAnotherAppsBundle() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let alpha = try writeApp(in: dir, file: "Alpha", id: "example.alpha", name: "Alpha Writer")
        try writeApp(in: dir, file: "Beta1", localized: "Alpha")
        try writeApp(in: dir, file: "Beta2", localized: "example.alpha")
        try writeApp(in: dir, file: "Beta3", localized: "Alpha Writer")
        for query in ["Alpha", "alpha.app", "example.alpha", "EXAMPLE.ALPHA", "Alpha Writer"] {
            #expect(path(ApplicationNames.installed(query, directories: [dir.path])) == real(alpha), "\(query)")
        }
        #expect(ApplicationNames.match("example.alpha", url: alpha) == .identity)
        #expect(ApplicationNames.match("example.alpha", url: dir.appending(path: "Beta2.app")) == .localized)
    }

    /// Two apps with the same identity are ambiguous even when a third has
    /// that name as a translation: nothing is opened.
    @Test func ambiguousIdentityIsRefusedNotHandedToATranslation() throws {
        let one = tempDir()
        let two = tempDir()
        defer { [one, two].forEach { try? FileManager.default.removeItem(at: $0) } }
        try writeApp(in: one, file: "Gamma")
        try writeApp(in: two, file: "Gamma")
        try writeApp(in: one, file: "Delta", localized: "Gamma")
        #expect(ApplicationNames.installed("Gamma", directories: [one.path, two.path]) == nil)
    }

    @Test func folderEntriesThatAreNotAppsAreIgnored() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appending(path: "Epsilon"), withIntermediateDirectories: true)
        try Data().write(to: dir.appending(path: "Epsilon.txt"))
        #expect(ApplicationNames.installed("Epsilon", directories: [dir.path]) == nil)
        #expect(ApplicationNames.installed("Epsilon", directories: [dir.appending(path: "missing").path]) == nil)
    }
}
