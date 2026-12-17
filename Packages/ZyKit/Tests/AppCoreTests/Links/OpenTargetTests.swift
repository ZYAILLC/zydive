// Portions derived from Freefall (MIT). See NOTICE.
import Foundation
import Testing

@testable import AppCore

/// `open "name"`: apps, plain folders, http(s) links and mail drafts only.
@Suite struct OpenTargetTests {
    let home = "/Homes/me"
    let folders: Set<String> = [
        "/Homes/me", "/Homes/me/Downloads", "/Homes/me/Desktop", "/Homes/me/Projects", "/Applications",
    ]
    let apps: [String: [String]] = [
        "/Applications": ["Safari.app", "Visual Studio Code.app", "Notes.txt"],
        "/System/Applications": ["System Settings.app", "Notes.app"],
        "/System/Applications/Utilities": ["Terminal.app"],
    ]

    func resolve(_ name: String) -> OpenTarget? {
        OpenTarget.resolve(name, home: home, isFolder: { folders.contains($0) }, list: { apps[$0] ?? [] })
    }

    func classify(_ name: String) -> Result<OpenTarget?, OpenTarget.LinkError> {
        Result { () throws(OpenTarget.LinkError) in
            try OpenTarget.classify(name, home: home, isFolder: { folders.contains($0) }, list: { apps[$0] ?? [] })
        }
    }

    func linkError(_ name: String) -> OpenTarget.LinkError? {
        do throws(OpenTarget.LinkError) {
            _ = try OpenTarget.linkURL(name)
            return nil
        } catch { return error }
    }

    @Test func openParsesAsACommandThatOnlyNamesItsTarget() {
        #expect(CommandParser.parse(#"open "Safari""#, width: nil, height: nil)?.parsed?.command == .open("Safari"))
        #expect(CommandParser.parse(#"open "~/Projects""#, width: nil, height: nil)?.parsed?.command == .open("~/Projects"))
        #expect(CommandParser.parse("Open the app and click Send", width: nil, height: nil) == nil)  // prose
    }

    @Test func resolvesFoldersAndApps() {
        #expect(resolve("downloads") == .folder(path: "/Homes/me/Downloads"))
        #expect(resolve("Desktop") == .folder(path: "/Homes/me/Desktop"))
        #expect(resolve("home") == .folder(path: "/Homes/me"))
        #expect(resolve("applications") == .folder(path: "/Applications"))
        #expect(resolve("~/Projects") == .folder(path: "/Homes/me/Projects"))
        #expect(resolve("~") == .folder(path: "/Homes/me"))
        #expect(resolve("safari") == .app(path: "/Applications/Safari.app"))
        #expect(resolve("visual studio code") == .app(path: "/Applications/Visual Studio Code.app"))
        #expect(resolve("System Settings") == .app(path: "/System/Applications/System Settings.app"))
        #expect(resolve("terminal.app") == .app(path: "/System/Applications/Utilities/Terminal.app"))
        #expect(resolve("Notes") == .app(path: "/System/Applications/Notes.app"))  // never Notes.txt
    }

    @Test func refusesFilesMissingThingsAndTraversal() {
        #expect(resolve("Nonexistent") == nil)
        #expect(resolve("") == nil)
        #expect(resolve("~/Projects/../../../etc") == nil)  // standardized, not a known folder
        #expect(resolve("/etc/passwd") == nil)  // only plain folders, never files
        #expect(resolve("~/Downloads/../Desktop") == .folder(path: "/Homes/me/Desktop"))
        #expect(resolve("Utilities/Terminal") == nil)  // app names have no slash
        #expect(resolve("~someone") == nil)
        #expect(resolve("Safari\0") == nil)
        #expect(resolve(String(repeating: "a", count: 201)) == nil)
    }

    @Test func webLinksAndMailDraftsAreAccepted() throws {
        for good in [
            "https://example.org", "http://example.org:8080/a", "https://example.org/a!", "HTTPS://example.org",
            "https://example.org/path?q=one&sort=two#top", "https://[2001:db8::1]/x",
            "mailto:me@example.org?subject=Hi%20there&body=Hello", "mailto:me@example.org",
        ] {
            let url = try #require(try OpenTarget.linkURL(good), "\(good)")
            #expect(url.absoluteString == good)
        }
        #expect(try OpenTarget.linkURL("  https://example.org  ")?.absoluteString == "https://example.org")
        #expect(try OpenTarget.linkURL("Safari") == nil)  // no scheme: an app or folder name
        #expect(try OpenTarget.linkURL("~/example.com") == nil)
    }

    @Test func otherSchemesAreRefusedAndNeverLookedUpAsApps() {
        for refused in [
            "file:///tmp/test", "file:///Applications/Safari.app", "ftp://example.org", "custom:abc",
            "data:text/plain,hello", "javascript:alert(1)", "x-apple-systempreferences:com.apple.preference.security",
            "vnc://host", "ssh://host", "tel:123", "facetime:someone@example.org", "Safari:open",
        ] {
            #expect(linkError(refused) == .scheme, "\(refused)")
            #expect(classify(refused) == .failure(.scheme), "\(refused)")
        }
        #expect(OpenTarget.LinkError.scheme.feedback.hasPrefix("open_scheme_refused"))
    }

    @Test func malformedLinksAndLinksWithCredentialsAreRefused() {
        for bad in [
            "https:///missing", "http://user@example.org", "https://user:secret@example.org/",
            "https://example.org:secret@evil.example/", "https://example.org:99999", "https://example.org:0",
            "https://example.org:", "https://example.org/%00", "https://example.org/%zz", "https://example.org/a b",
            "https://exa%6dple.org/", "https://example.org/\\evil", "mailto://other@example.org",
            "mailto:a@example.org?attach=example", "mailto:a@example.org?subject=test%0D%0Aheader", "mailto:missing",
            "mailto:a@example.org#x", "https://" + String(repeating: "a", count: 200) + ".org",
        ] {
            #expect(linkError(bad) == .invalid, "\(bad)")
        }
        #expect(OpenTarget.LinkError.invalid.feedback.hasPrefix("open_invalid_url"))
    }

    @Test func classifyPrefersLinksThenAppsAndFolders() throws {
        #expect(try classify("https://example.org").get() == .link(URL(string: "https://example.org")!))
        #expect(try classify("Safari").get() == .app(path: "/Applications/Safari.app"))
        #expect(try classify("downloads").get() == .folder(path: "/Homes/me/Downloads"))
        #expect(try classify("example.com").get() == nil)  // a bare domain is not an app; instant links handle it
    }
}

@Suite struct InstantLinkTests {
    @Test func bareDomainsBecomeHTTPSLinks() {
        let cases: [(String, String)] = [
            ("example.com", "https://example.com"),
            ("Amazon.com", "https://Amazon.com"),
            ("example.org:8443", "https://example.org:8443"),
            ("github.com/trending", "https://github.com/trending"),
            ("example.com/path?q=one&sort=two#top", "https://example.com/path?q=one&sort=two#top"),
            ("example.org:8443/path", "https://example.org:8443/path"),
            ("news.bbc.co.uk", "https://news.bbc.co.uk"),
            ("example.com/path.", "https://example.com/path."),
        ]
        for (name, address) in cases { #expect(InstantLink.address(name) == address, "\(name)") }
    }

    @Test func explicitLinksAreKeptAsWrittenEvenWhenTheyWillBeRefused() {
        for name in [
            "http://example.org:8080/a", "HTTPS://example.org", "mailto:me@example.org?subject=Hi", "file:///tmp/test",
            "custom:abc", "http://example.com.", "example.com:80a",
        ] {
            #expect(InstantLink.address(name) == name, "\(name)")
        }
    }

    @Test func appFileAndFolderNamesKeepTheirMeaning() {
        for name in [
            "Safari.app", "com.apple.Safari", "README.md", "Downloads", "~/example.com", "/tmp/example.org", "Notes",
            "budget.csv", "notes.notatld", "photo.heic", "Amazon.com.", "example.com!", "exa_mple.com",
            "-example.com", "例子.com",
        ] {
            #expect(InstantLink.address(name) == nil, "\(name)")
        }
    }

    @Test func theTLDListIsTheIANARootZone() {
        let tlds = TopLevelDomains.all
        #expect(["com", "org", "io", "uk", "de", "dev", "app", "cn"].allSatisfy(tlds.contains))
        #expect(tlds.isDisjoint(with: ["csv", "notatld", "heic", "local", "localhost"]))
        #expect(tlds.allSatisfy { $0.allSatisfy { $0.isASCII && $0.isLowercase && $0.isLetter } })
        #expect(tlds.count > 1000)
    }
}
