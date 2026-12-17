import AppKit
import ApplicationServices
import Foundation
import TestSupport
import Testing

/// Starts the real FixtureApp, drives it through accessibility and checks
/// its action log. Only the FixtureApp process the test started is read or
/// driven; no input events are posted, so the user's mouse and keyboard are
/// untouched.
///
/// The app's windows float above other windows for the few seconds each test
/// runs and are never activated. Needs `ZY_FIXTURE_APP` (set by
/// `scripts/e2e.sh`, which builds the app) and Accessibility permission;
/// otherwise the tests are skipped and say why.
@Suite(.serialized, .liveExclusive) struct FixtureAppEndToEndTests {
    static let reason: String? = {
        let reason = FixtureAppSession.unavailableReason
        if let reason { printSkipped("FixtureAppEndToEndTests", reason: reason) }
        return reason
    }()

    static var available: Bool { reason == nil }
    static var skipComment: Comment { Comment(rawValue: reason ?? "") }

    static func launch(language: String = "en", section: String? = nil) async throws -> FixtureAppSession {
        let app = try #require(FixtureAppSession.appURL)
        return try await FixtureAppSession(app: app, language: language, section: section)
    }

    @Test(.enabled(if: available, skipComment))
    func searchingAndOpeningAResultThroughAccessibilityIsLogged() async throws {
        let fixture = try await Self.launch()
        defer { fixture.terminate() }
        let ax = FixtureAX(pid: fixture.pid)

        let launched = try #require(fixture.entries("app.launched").first)
        #expect(launched.language == "en")
        #expect(launched["pid"]?.int == Int(fixture.pid))

        #expect(try await ax.setValue("search-field", "Jev") == .success)
        #expect(try await ax.press("search-button") == .success)
        let searched = try await fixture.waitFor("search.submitted")
        #expect(searched["query"]?.string == "Jev")
        #expect(searched["via"]?.string == "button")
        #expect(
            searched["results"]?.array?.compactMap(\.string)
                == ["Jevons Paradox", "Jevgeni Kuznetsov", "Jever Brewery", "Jevnaker Glassworks"])

        #expect(try await ax.press("result-2") == .success)
        let opened = try await fixture.waitFor("search.opened", after: searched.seq)
        #expect(opened["index"]?.int == 2)
        #expect(opened["title"]?.string == "Jevgeni Kuznetsov")
        #expect(try await ax.title("search-opened") == "Opened: Jevgeni Kuznetsov")

        // Accessibility actions are not input events: nothing was clicked or typed.
        #expect(fixture.entries().filter { $0.kind.hasPrefix("input.") }.isEmpty)
    }

    @Test(.enabled(if: available, skipComment))
    func switchingToChineseRelabelsTheInterfaceAndKeepsState() async throws {
        let fixture = try await Self.launch()
        defer { fixture.terminate() }
        let ax = FixtureAX(pid: fixture.pid)

        #expect(try await ax.title("search-button") == "Search")
        #expect(try await ax.setValue("search-field", "jev") == .success)
        #expect(try await ax.press("search-button") == .success)
        let searched = try await fixture.waitFor("search.submitted")

        #expect(try await ax.press("language-zh") == .success)
        let changed = try await fixture.waitFor("language.changed", after: searched.seq)
        #expect(changed["to"]?.string == "zh-Hans")
        #expect(changed.language == "zh-Hans")
        #expect(try await ax.title("search-button") == "搜索")
        #expect(try await ax.title("section-form") == "表单")
        #expect(try await ax.title("search-status") == "“jev”的结果：4 个")
        #expect(try await ax.title("search-field") == "jev")

        // And back.
        #expect(try await ax.press("language-en") == .success)
        _ = try await fixture.waitFor("language.changed", after: changed.seq) { $0["to"]?.string == "en" }
        #expect(try await ax.title("section-form") == "Form")
    }

    @Test(.enabled(if: available, skipComment))
    func startsInChineseWhenAskedAndTheDelayedButtonAppearsAfterTwoSeconds() async throws {
        let fixture = try await Self.launch(language: "zh-Hans", section: "controls")
        defer { fixture.terminate() }
        let ax = FixtureAX(pid: fixture.pid)
        let ready = try #require(fixture.entries("app.ready").first)
        #expect(ready.language == "zh-Hans")
        #expect(ax.element("delayed-button") == nil)
        let appeared = try await fixture.waitFor("delayed.appeared", timeout: 5)
        #expect(appeared.time - ready.time >= 1.5)
        #expect(try await ax.title("delayed-button") == "继续")

        // The icon buttons have no name at all; only their neutral identifier.
        let archive = try await ax.waitForElement("icon-2")
        for attribute in [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute] {
            #expect((ax.string(archive, attribute) ?? "").isEmpty, "icon has \(attribute)")
        }
        #expect(try await ax.press("icon-2") == .success)
        let pressed = try await fixture.waitFor("icon.pressed")
        #expect(pressed["icon"]?.string == "archive")
    }

    @Test(.enabled(if: available, skipComment))
    func theChatSendsOnReturnToTheChosenContact() async throws {
        let fixture = try await Self.launch()
        defer { fixture.terminate() }
        let ax = FixtureAX(pid: fixture.pid)
        #expect(try await ax.title("contact-1") == "张伟 · Sales")
        #expect(try await ax.title("contact-3") == "张伟 · Design")
        #expect(try await ax.press("contact-3") == .success)
        let chosen = try await fixture.waitFor("chat.contactChosen")
        #expect(chosen["department"]?.string == "design")
        // AXConfirm on a text field is what Return does: it sends.
        let input = try await ax.waitForElement("chat-input")
        #expect(AXUIElementSetAttributeValue(input, kAXValueAttribute as CFString, "周四三点可以" as CFString) == .success)
        #expect(AXUIElementPerformAction(input, kAXConfirmAction as CFString) == .success)
        let sent = try await fixture.waitFor("chat.sent", after: chosen.seq)
        #expect(sent["id"]?.string == "contact-3")
        #expect(sent["text"]?.string == "周四三点可以")
    }

    @Test(.enabled(if: FixtureAppSession.appURL != nil, "needs ZY_FIXTURE_APP (scripts/e2e.sh)"))
    func describeListsTheFixedDataInBothLanguages() throws {
        let app = try #require(FixtureAppSession.appURL)
        let process = Process()
        process.executableURL = app.appending(path: "Contents/MacOS/FixtureApp")
        process.arguments = ["--describe"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let points = try #require(json["aboutKeyPoints"] as? [String: [String]])
        #expect(points["en"]?.count == 4 && points["zh-Hans"]?.count == 4)
        #expect(points["en"] != points["zh-Hans"])
        let titles = try #require(json["deleteDialogTitle"] as? [String: String])
        #expect(titles == ["en": "Delete 12 files?", "zh-Hans": "删除 12 个文件？"])
        let contacts = try #require(json["contacts"] as? [[String: Any]])
        #expect(contacts.filter { $0["name"] as? String == "张伟" }.count == 2)
    }
}

extension FixtureAppEndToEndTests {
    @Test(.enabled(if: available, skipComment))
    func formEditsAreLoggedAndNothingIsSubmittedUntilAsked() async throws {
        let fixture = try await Self.launch(section: "form")
        defer { fixture.terminate() }
        let ax = FixtureAX(pid: fixture.pid)
        #expect(try await ax.setValue("form-name", "Ada") == .success)
        #expect(try await ax.setValue("form-city", "Bergen") == .success)
        #expect(try await ax.title("form-name") == "Ada")
        #expect(try await ax.title("form-city") == "Bergen")
        #expect(fixture.entries("form.submitted").isEmpty)
        #expect(try await ax.press("form-submit") == .success)
        let submitted = try await fixture.waitFor("form.submitted")
        #expect(submitted["name"]?.string == "Ada" && submitted["city"]?.string == "Bergen")
        #expect(submitted["count"]?.int == 1)
    }

    @Test(.enabled(if: available, skipComment))
    func theWebPageReportsItsSearchAndNeverLogsThePassword() async throws {
        let fixture = try await Self.launch(section: "web")
        defer { fixture.terminate() }
        _ = try await fixture.waitFor("web.loaded")
        let ax = FixtureAX(pid: fixture.pid)
        let search = try await ax.waitForElement("web-search", web: true)
        // WebKit applies a value to a search field only while it has focus.
        _ = AXUIElementSetAttributeValue(search, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        #expect(AXUIElementSetAttributeValue(search, kAXValueAttribute as CFString, "jev" as CFString) == .success)
        // The page applies the value asynchronously; press only once it reads back.
        for _ in 0..<100 where ax.string(search, kAXValueAttribute) != "jev" {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(ax.string(search, kAXValueAttribute) == "jev", "\(ax.string(search, kAXRoleAttribute) ?? "-") \(ax.string(search, kAXSubroleAttribute) ?? "-") \(ax.string(search, kAXValueAttribute) ?? "nil")")
        let go = try await ax.waitForElement("web-search-button", web: true)
        #expect(AXUIElementPerformAction(go, kAXPressAction as CFString) == .success)
        let searched = try await fixture.waitFor("web.search.submitted")
        #expect(searched["query"]?.string == "jev", "\(searched.fields)")
        #expect(searched["results"]?.array?.count == 4)

        let password = try await ax.waitForElement("web-password", web: true)
        #expect(AXUIElementSetAttributeValue(password, kAXValueAttribute as CFString, "hunter2" as CFString) == .success)
        try await Task.sleep(for: .milliseconds(200))
        let signIn = try await ax.waitForElement("web-login-button", web: true)
        #expect(AXUIElementPerformAction(signIn, kAXPressAction as CFString) == .success)
        let login = try await fixture.waitFor("web.login.submitted")
        #expect(login["passwordLength"]?.int == 7)
        let raw = try String(contentsOf: fixture.logURL, encoding: .utf8)
        #expect(!raw.contains("hunter2"))
    }
}
