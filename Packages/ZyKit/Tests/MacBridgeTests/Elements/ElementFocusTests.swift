import AppCore
import CoreGraphics
import Foundation
import MacBridge
import Testing

@Suite struct ElementFocusTests {
    typealias F = WalkFixtures

    @Test func aFocusedPasswordFieldIsReportedAsSecureAndItsValueIsNeverRead() throws {
        let secure = FakeNode("AXTextField", subrole: "AXSecureTextField", placeholder: "Password", value: "hunter2")
        let app = FakeNode.app([FakeNode.window([secure])])
        app.focus = secure
        let focus = try #require(ElementWalk.focus(root: app))
        #expect(focus.isSecure)
        #expect(focus.role == "AXSecureTextField")
        #expect(focus.name == "Password")
        #expect(secure.valueReads == 0)
    }

    @Test func aSearchFieldInTheToolbarOutsideTheWebPageLooksLikeAnAddressBar() throws {
        let address = FakeNode("AXTextField", label: "Address and search bar", identifier: "omnibox", value: "https://example.com")
        let toolbar = FakeNode("AXToolbar", children: [address])
        let app = FakeNode.app([FakeNode.window([toolbar])])
        app.focus = address
        let focus = try #require(ElementWalk.focus(root: app))
        #expect(focus == FocusedElement(
            role: "AXTextField", name: "Address and search bar", identifier: "omnibox",
            traits: ElementTraits(inWebArea: false, inToolbar: true)))
        #expect(address.valueReads == 0)
    }

    @Test func anUnnamedFieldInAWebDialogTakesItsAncestorsNameAndTheDialogText() throws {
        let field = FakeNode("AXTextField")
        let group = FakeNode("AXGroup", label: "Reply box", children: [field])
        let dialog = FakeNode(
            "AXGroup", subrole: "AXApplicationDialog", title: "Send message?",
            children: [F.text("It goes to everyone in the team."), group])
        let web = FakeNode("AXWebArea", title: "Chat", children: [dialog])
        let app = FakeNode.app([FakeNode.window([web], title: "Team chat")])
        app.focus = field
        let focus = try #require(ElementWalk.focus(root: app))
        #expect(focus.name == "Reply box")
        #expect(focus.dialog == "Send message? It goes to everyone in the team.")
        #expect(focus.traits == ElementTraits(inWebArea: true, inToolbar: false))
    }

    @Test func theWindowTitleIsNeverTheFieldsName() throws {
        let field = FakeNode("AXTextArea")
        let app = FakeNode.app([FakeNode.window([field], title: "Delete all files")])
        app.focus = field
        let focus = try #require(ElementWalk.focus(root: app))
        #expect(focus.name == "")
        #expect(focus.dialog == "")
    }

    @Test func noFocusOrAnAppThatDoesNotAnswerGivesNothing() {
        let app = FakeNode.app([FakeNode.window([F.button("OK")])])
        #expect(ElementWalk.focus(root: app) == nil)
        let field = FakeNode("AXTextField", title: "Name")
        field.hung = true
        app.focus = field
        #expect(ElementWalk.focus(root: app) == nil)
    }

    /// A web view in an app that is not in front names no focused element;
    /// its focused field still has its own focus flag, and is found by it.
    @Test func aFieldThatSaysItHasTheFocusIsFoundWhenTheAppNamesNone() throws {
        let field = FakeNode("AXTextField", placeholder: "Message")
        field.focusFlag = true
        let other = FakeNode("AXTextField", placeholder: "Search")
        let web = FakeNode("AXWebArea", title: "Chat", children: [FakeNode("AXGroup", children: [other, field])])
        let window = FakeNode.window([web], title: "Chat")
        let app = FakeNode.app([window])
        app.focusWindow = window
        let focus = try #require(ElementWalk.focus(root: app))
        #expect(focus.role == "AXTextField")
        #expect(focus.name == "Message")
        #expect(focus.traits.inWebArea)
        #expect(field.valueReads == 0)
    }

    /// The fallback only finds text inputs: a focused button, or a field
    /// without the flag, leaves the focus unknown.
    @Test func withoutAFocusedTextInputTheFocusStaysUnknown() {
        let button = F.button("Send")
        button.focusFlag = true
        let window = FakeNode.window([button, FakeNode("AXTextField", placeholder: "Message")])
        let app = FakeNode.app([window])
        app.focusWindow = window
        #expect(ElementWalk.focus(root: app) == nil)
    }

    @Test func theWorkerRefusesFocusReadsItMayNotMake() async throws {
        let vault = TargetProcess(pid: 1, startedAt: Date(), bundleID: "com.example.vault")
        let worker = AXWorker(trusted: { true }, isAlive: { _ in true })
        guard case .failure(.neverRead) = await worker.focus(of: vault, neverRead: ["com.example.vault"]) else {
            Issue.record("expected never_read")
            return
        }
        let untrusted = AXWorker(trusted: { false })
        guard case .failure(.noPermission) = await untrusted.focus(of: vault) else {
            Issue.record("expected no_permission")
            return
        }
        let me = try #require(ProcessLookup.target(pid: getpid()))
        guard case .failure(.ownProcess) = await worker.focus(of: me) else {
            Issue.record("expected own_process")
            return
        }
        let gone = AXWorker(trusted: { true }, isAlive: { _ in false })
        guard case .failure(.targetGone) = await gone.focus(of: vault) else {
            Issue.record("expected target_gone")
            return
        }
    }
}
