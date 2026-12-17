import Foundation
import Testing

@testable import MacBridge

/// What `open "name"` opens on the Mac, decided without opening anything.
@Suite struct OpenPlanTests {
    static let home = "/Users/test"
    static let folders: Set<String> = ["/Users/test/Downloads", "/Users/test", "/tmp/reports"]

    func plan(_ name: String) -> WorkspaceOpener.Plan {
        WorkspaceOpener.plan(name, home: Self.home, isFolder: { Self.folders.contains($0) })
    }

    @Test func webLinksAndMailDraftsOpenAsLinks() {
        #expect(plan("https://example.com/a?b=1") == .link(URL(string: "https://example.com/a?b=1")!))
        #expect(plan(" http://example.com ") == .link(URL(string: "http://example.com")!))
        #expect(plan("mailto:ann@example.com") == .link(URL(string: "mailto:ann@example.com")!))
    }

    @Test func refusedLinksNeverFallThroughToAnApp() {
        for name in [
            "file:///etc/passwd", "javascript:alert(1)", "vscode://open", "https://user:pw@example.com",
            "ftp://example.com", "x-apple.systempreferences:com.apple.preference.security",
        ] {
            #expect(plan(name) == .refused, "\(name)")
        }
    }

    @Test func plainFoldersOpenAsFolders() {
        #expect(plan("downloads") == .folder(URL(fileURLWithPath: "/Users/test/Downloads", isDirectory: true)))
        #expect(plan("~/Downloads") == .folder(URL(fileURLWithPath: "/Users/test/Downloads", isDirectory: true)))
        #expect(plan("/tmp/reports") == .folder(URL(fileURLWithPath: "/tmp/reports", isDirectory: true)))
    }

    @Test func everythingElseIsAnAppNameNeverAFile() {
        #expect(plan("Notes") == .app("Notes"))
        #expect(plan("com.apple.Notes") == .app("com.apple.Notes"))
        // A file path is not a folder: it goes to the app lookup, which only
        // finds apps by name or bundle id, so no file is ever opened.
        #expect(plan("/tmp/reports/run.sh") == .app("/tmp/reports/run.sh"))
    }
}
