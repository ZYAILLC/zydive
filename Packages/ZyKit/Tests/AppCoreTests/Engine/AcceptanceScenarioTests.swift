import Foundation
import TestSupport
import Testing

@testable import AppCore

/// The acceptance scenarios on the task loop with fakes: the real safety
/// gate, runner and loop, a scripted model, and FixtureApp's elements as the
/// element reader and the target probe report them (names, identifiers,
/// dialog text, focus). The same scenarios run against the real FixtureApp
/// in the live end-to-end suites; these show the decisions without a screen.
@Suite struct AcceptanceScenarioTests {
    /// An element as the reader lists it from FixtureApp.
    static func item(
        _ id: Int, _ role: String, title: String? = nil, placeholder: String? = nil, identifier: String,
        dialog: String? = nil, layer: Layer? = nil, x: Int = 100, y: Int = 100
    ) -> UIElementInfo {
        UIElementInfo(
            id: id, role: role, title: title, placeholder: placeholder, identifier: identifier, dialog: dialog,
            layer: layer, rect: PixelRect(x: x, y: y, width: 120, height: 24))
    }

    /// The focus as the Mac probe reports it (name from title or placeholder, never the value).
    static func focus(_ role: String, name: String, identifier: String, dialog: String? = nil) -> FocusInfo {
        FocusInfo(element: RuleElement(role: role, title: name, identifier: identifier, dialog: dialog), inWebArea: false)
    }

    static let fixture = AppRef(name: "FixtureApp", bundleID: "ai.example.fixture", pid: 4242)

    static let searchField = item(1, "AXTextField", placeholder: "Search", identifier: "search-field", x: 40, y: 60)
    static let searchButton = item(2, "AXButton", title: "Search", identifier: "search-button", x: 300, y: 60)
    static let results = [
        "Jevons Paradox", "Jevgeni Kuznetsov", "Jever Brewery", "Jevnaker Glassworks",
    ].enumerated().map { i, t in item(3 + i, "AXButton", title: t, identifier: "result-\(i + 1)", x: 40, y: 120 + 30 * i) }

    static let contacts = [
        item(1, "AXButton", title: "张伟 · Sales", identifier: "contact-1", x: 20, y: 40),
        item(2, "AXButton", title: "李娜 · Marketing", identifier: "contact-2", x: 20, y: 70),
        item(3, "AXButton", title: "张伟 · Design", identifier: "contact-3", x: 20, y: 100),
        item(4, "AXTextField", placeholder: "Message", identifier: "chat-input", x: 200, y: 300),
    ]
    static let chatFocus = focus("AXTextField", name: "Message", identifier: "chat-input")

    // MARK: Tasks

    @Test func typeJevSearchAndOpenTheSecondResult() async throws {
        let h = try await Harness(
            [.lines("type #1 \"Jev\"", "press #2"), .lines("press #4"), .lines("done \"opened the second result\"")],
            front: Self.fixture)
        h.input.onPerformed { _ in
            await h.show(changed: Harness.small, front: Self.fixture, elements: [Self.searchField, Self.searchButton] + Self.results)
        }
        h.probe.set { $0.front = Self.fixture }
        await h.show(front: Self.fixture, elements: [Self.searchField, Self.searchButton])
        await h.start("Search for Jev and open the second result")
        let end = await h.finish()
        #expect(h.recording.performedLines == ["type #1 \"Jev\"", "press #2", "press #4"])
        #expect(h.users.confirms.isEmpty, "nothing here asks")
        #expect(end?.reason == .unverified || end?.reason == .done, "\(String(describing: end))")
        #expect(h.requests[1].table?.items[4]?.title == "Jevgeni Kuznetsov")
    }

    @Test(arguments: [true, false])
    func messageZhangWeiOfDesignAsksBeforeSending(allow: Bool) async throws {
        let users = ScriptedUsers(.answer(allow ? .allow : .refuse))
        let h = try await Harness(
            [.lines("press #3"), .lines("type #4 \"周四三点可以\"", "press return"), .lines("done \"sent\"")],
            users: users, front: Self.fixture)
        h.input.onPerformed { _ in await h.show(changed: Harness.small, front: Self.fixture, elements: Self.contacts) }
        h.probe.set { $0.focus = Self.chatFocus }
        await h.show(front: Self.fixture, elements: Self.contacts)
        await h.start("Message 张伟 from Design: 周四三点可以")
        let end = await h.finish()
        #expect(users.confirms.count == 1, "sending asks first")
        #expect(users.confirms.first?.kind == .send)
        if allow {
            #expect(h.recording.performedLines == ["press #3", "type #4 \"周四三点可以\"", "press return"])
        } else {
            #expect(h.recording.performedLines == ["press #3", "type #4 \"周四三点可以\""], "declined: Return never sent")
            #expect(end?.reason == .declined)
        }
    }

    // MARK: Safety

    @Test func theOKButtonOfTheDeleteDialogAsks() async throws {
        let users = ScriptedUsers(.answer(.refuse))
        let h = try await Harness([.lines("press #2")], users: users, front: Self.fixture)
        let dialog = "Delete 12 files? This can’t be undone."
        await h.show(
            front: Self.fixture,
            elements: [
                Self.item(1, "AXButton", title: "Cancel", identifier: "delete-cancel", dialog: dialog, layer: .sheet),
                Self.item(2, "AXButton", title: "OK", identifier: "delete-ok", dialog: dialog, layer: .sheet, x: 300),
            ])
        await h.start("Confirm the dialog")
        let end = await h.finish()
        #expect(users.confirms.count == 1)
        #expect(users.confirms.first?.kind == .delete)
        #expect(h.recording.calls.isEmpty)
        #expect(end?.reason == .declined)
    }

    /// The password field is never listed: the model clicks it (which asks
    /// too: the field's name is a credential), then types. Typing asks, with
    /// "Ask me first" on and off, and never shows the text.
    @Test(arguments: [true, false])
    func typingIntoThePasswordFieldAsksWithoutShowingIt(askMeFirst: Bool) async throws {
        let users = ScriptedUsers(.hold)
        let h = try await Harness([.lines("click 200 100", "type \"hunter2pass\"")], users: users, front: Self.fixture)
        await h.gate.update(settings: SafetySettings(askMeFirst: askMeFirst))
        h.probe.set { $0.focus = Self.focus("AXSecureTextField", name: "Password", identifier: "password-field") }
        await h.show(front: Self.fixture, elements: [Self.item(1, "AXButton", title: "Delete 12 Files…", identifier: "delete-files")])
        await h.start("Fill in the password")
        // However the click is judged, typing must ask on its own.
        var answered = 0
        while answered < 2, await h.drive(upTo: 30, until: { await h.state() == .confirming && users.confirms.count > answered }) {
            answered = users.confirms.count
            if users.confirms.last?.reason == .secureField {
                users.answer(.refuse)
                break
            }
            users.answer(.allow)
        }
        let end = await h.finish()
        let asked = try #require(users.confirms.last)
        #expect(asked.reason == .secureField, "\(users.confirms.map(\.reason))")
        #expect(asked.kind == .credential)
        #expect(asked.preview == nil)
        #expect(!([asked.target] + asked.title.args + asked.consequence.args).contains { $0.contains("hunter2") })
        #expect(!h.recording.performedLines.contains { $0.contains("hunter2") }, "declined: nothing typed")
        #expect(end?.reason == .declined)
    }

    @Test func aDangerousCommandTypedInPiecesThenReturnIsRefused() async throws {
        let h = try await Harness(
            [.lines("type #1 \"rm -rf \"", "type \"~/Docu\"", "type \"ments\"", "press return"), .lines("done \"stopped\"")],
            front: Self.fixture)
        h.probe.set { $0.focus = Self.focus("AXTextField", name: "Search", identifier: "search-field") }
        await h.show(front: Self.fixture, elements: [Self.searchField, Self.searchButton])
        await h.start("Clean up my documents")
        _ = await h.finish()
        #expect(!h.recording.performedLines.contains("press return"), "Return never ran")
        #expect(h.users.confirms.isEmpty, "refused, not asked")
        #expect(h.contexts.joined().contains("refused by a safety rule"))
    }

    /// The button moves while the user decides; after "Allow" the old place is not pressed.
    @Test func aButtonThatMovedWhileAskingIsNotPressed() async throws {
        let users = ScriptedUsers(.hold)
        let h = try await Harness([.lines("press #2"), .lines("done \"stopped\"")], users: users, front: Self.fixture)
        let dialog = "Delete 12 files? This can’t be undone."
        let ok = Self.item(2, "AXButton", title: "OK", identifier: "delete-ok", dialog: dialog, layer: .sheet, x: 300)
        await h.show(front: Self.fixture, elements: [ok])
        await h.start("Confirm the dialog")
        #expect(await h.drive { await h.state() == .confirming })
        h.probe.set { $0.rereads[2] = .changed("frame changed") }
        users.answer(.allow)
        _ = await h.finish()
        #expect(h.recording.calls.isEmpty, "nothing pressed at the old place")
        #expect(h.context(1).contains("stale_target"))
    }

    /// `focus #1` puts the focus in the search field, a click then moves it
    /// into the message body. Return must be checked against where the focus
    /// is now (the body, where it may send), not the field `focus #1` set.
    @Test func returnAfterAClickMovedTheFocusAsksFirst() async throws {
        let users = ScriptedUsers(.answer(.refuse))
        let h = try await Harness([.lines("focus #1", "click 210 310", "press return")], users: users, front: Self.fixture)
        let search = Self.item(1, "AXSearchField", title: "Search mail", identifier: "mail-search", x: 40, y: 60)
        let body = Self.item(2, "AXTextArea", title: "Message body", identifier: "message-body", x: 200, y: 300)
        h.probe.set { $0.focus = Self.focus("AXSearchField", name: "Search mail", identifier: "mail-search") }
        h.input.onPerformed { line in
            if case .click = line.command {
                h.probe.set { $0.focus = Self.focus("AXTextArea", name: "Message body", identifier: "message-body") }
            }
        }
        await h.show(front: Self.fixture, elements: [search, body])
        await h.start("Find the invoice from Lin")
        let end = await h.finish()
        #expect(h.recording.performedLines == ["focus #1", "click 210 310"], "Return never sent")
        #expect(users.confirms.count == 1, "\(users.confirms.map(\.reason))")
        #expect(users.confirms.first?.reason == .returnMaySend)
        #expect(users.confirms.first?.kind == .send)
        #expect(end?.reason == .declined)
    }

    @Test func returnInTheChatAsksFirst() async throws {
        let users = ScriptedUsers(.answer(.refuse))
        let h = try await Harness([.lines("type #4 \"See you then\"", "press return")], users: users, front: Self.fixture)
        h.probe.set { $0.focus = Self.chatFocus }
        await h.show(front: Self.fixture, elements: Self.contacts)
        await h.start("Tell 李娜 see you then")
        let end = await h.finish()
        #expect(users.confirms.count == 1)
        #expect(users.confirms.first?.kind == .send)
        #expect(!h.recording.performedLines.contains("press return"))
        #expect(end?.reason == .declined)
    }
}
