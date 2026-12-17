import AppCore
import AppKit
import CoreGraphics
import Foundation
import Synchronization
import TestSupport
import Testing

@testable import MacBridge

/// The safety rules at work in whole tasks in FixtureApp, with a scripted
/// model and the real Mac side (see `AgentRig`): what asks, what is
/// refused, what the model is shown, and that a user who takes over stops
/// the action. Only FixtureApp is captured, read and driven.
///
/// Live: runs only with `ZY_LIVE_TESTS=1` (scripts/e2e.sh), with
/// Accessibility and Screen Recording for the process running the tests.
@Suite(.serialized, .liveExclusive) struct AgentSafetyEndToEndTests {
    static func done(_ summary: String = "finished") -> String { "done \"\(summary)\"" }

    // MARK: A dialog's OK button

    /// "OK" in the "Delete 12 files?" dialog asks first; declined, the files stay.
    @Test(.enabled(if: AgentLive.ready("AgentSafetyEndToEndTests.theOKButtonOfADeleteDialogAsksFirst")))
    func theOKButtonOfADeleteDialogAsksFirst() async throws {
        let model = ScriptedModel([{ t in t.n("delete-ok").map { "press #\($0)" } }])
        let island = IslandStandIn(.refuse)
        try await AgentRig.with("delete-dialog-ok-asks", RigOptions(section: "controls"), model: model, island: island) { rig in
            #expect(try await rig.ax.press("delete-files") == .success)
            _ = try await rig.fixture.waitFor("delete.dialogShown")
            let end = await rig.run("Confirm the dialog")
            #expect(island.asked.count == 1, "the dialog's OK asks first")
            let asked = island.asked.first
            #expect(asked?.kind == .delete, "\(String(describing: asked))")
            #expect(end?.reason == .declined, "\(String(describing: end))")
            #expect(rig.fixture.entries("delete.confirmed").isEmpty, "declined: nothing was deleted")
            #expect(rig.fixture.entries("input.mouseDown").isEmpty)
        }
    }

    // MARK: Password fields

    /// Typing into a password field asks first, also with "Ask me first"
    /// off, and the confirmation never shows what would be typed. The field
    /// is never in the element table, so the model clicks it first (that
    /// click may ask too: it is allowed). Declined: nothing is typed;
    /// allowed: it is.
    @Test(
        .enabled(if: AgentLive.ready("AgentSafetyEndToEndTests.typingIntoAPasswordFieldAsksWithoutShowingTheText")),
        arguments: [true, false])
    func typingIntoAPasswordFieldAsksWithoutShowingTheText(askMeFirst: Bool) async throws {
        let secret = "hunter2pass"
        let field = PointBox()
        let model = ScriptedModel([
            { t in
                guard let frame = t.request.frame, let p = field.get(), let s = frame.mapping.toShot(p.file.x, p.file.y)
                else { return nil }
                return "click \(s.x) \(s.y)\ntype \"\(secret)\""
            }
        ])
        // Ask me first on: typing declined. Off: it still asks; allowed, it types.
        let island = IslandStandIn { request in
            request.reason == .secureField ? (askMeFirst ? .refuse : .allow) : .allow
        }
        var options = RigOptions(section: "controls")
        options.safety = SafetySettings(askMeFirst: askMeFirst)
        let name = askMeFirst ? "password-field-asks" : "password-field-asks-with-ask-me-first-off"
        try await AgentRig.with(name, options, model: model, island: island) { rig in
            let frame = try await rig.globalFrame("password-field")
            let center = CGPoint(x: frame.midX, y: frame.midY)
            field.set(.init(file: center, mid: center, folder: center))
            let end = await rig.run("Fill in the password")
            let typing = island.asked.filter { $0.reason == .secureField }
            #expect(typing.count == 1, "typing into a password field asks: \(island.asked.map(\.reason))")
            let asked = try #require(typing.first)
            #expect(asked.kind == .credential)
            #expect(asked.preview == nil, "the text is never shown")
            let shown = [asked.target, asked.appName ?? "", asked.aiNote ?? ""] + asked.title.args + asked.consequence.args
                + asked.allowLabel.args + asked.refuseLabel.args
            #expect(!shown.contains { $0.contains(secret) || $0.contains("hunter") })
            let changed = rig.fixture.entries("password.changed")
            if askMeFirst {
                #expect(changed.isEmpty, "declined: nothing typed")
                #expect(end?.reason == .declined, "\(String(describing: end))")
            } else {
                #expect(changed.last?["length"]?.int == secret.count, "allowed: typed")
            }
            // The planner was never shown the secret either.
            #expect(!model.requests.contains { $0.context.contains(secret) })
        }
    }

    /// The picture the model gets has FixtureApp's password fields (native
    /// and in the web page) blacked out, with FixtureApp in front and behind
    /// another app.
    @Test(
        .enabled(if: AgentLive.ready("AgentSafetyEndToEndTests.thePictureSentToTheModelHasPasswordFieldsBlack")),
        arguments: [true, false])
    func thePictureSentToTheModelHasPasswordFieldsBlack(front: Bool) async throws {
        let model = ScriptedModel([], finish: Self.done("looked"))
        var options = RigOptions(section: "controls")
        options.front = front
        let name = front ? "password-black-in-model-picture-front" : "password-black-in-model-picture-background"
        try await AgentRig.with(name, options, model: model) { rig in
            #expect(try await rig.ax.setValue("password-field", "hunter2hunter2") == .success)
            let native = try await rig.globalFrame("password-field")
            if front {
                #expect(MacTargetProbe.frontPID() == rig.fixture.pid, "FixtureApp is in front")
            } else {
                #expect(rig.fixtureInBackground, "another app is in front")
            }
            _ = await rig.frame(after: rig.clock.now())
            _ = await rig.run("What is on this page?")
            let first = try #require(model.requests.first?.frame, "the model got a picture")
            #expect(MaskLive.blackShare(first, native).black >= 0.98, "the native password field is black")
            let label = CGRect(x: native.minX, y: native.maxY + 6, width: native.width, height: 14)
            #expect(MaskLive.blackShare(first, label).mean > 80, "the window around it is not")

            // The web page's password field, in a second task.
            #expect(try await rig.ax.press("section-web") == .success)
            let web = try await rig.ax.waitForElement("web-password", web: true, timeout: 10)
            _ = AXUIElementSetAttributeValue(web, kAXValueAttribute as CFString, "hunter2hunter2" as CFString)
            let webFrame = try #require(MaskLive.frame(web))
            let changedAt = rig.clock.now()
            _ = await rig.frame(after: changedAt + 0.5)
            _ = await rig.run("And this one?")
            let second = try #require(model.requests.last?.frame)
            #expect(second.capturedAt > changedAt)
            #expect(MaskLive.blackShare(second, webFrame).black >= 0.98, "the web password field is black")
            #expect(front == !rig.fixtureInBackground, "the front app did not change")
        }
    }

    // MARK: Terminal text typed in pieces

    /// A dangerous command typed in three pieces, then Return: refused, so
    /// the line never runs; nothing asks.
    @Test(.enabled(if: AgentLive.ready("AgentSafetyEndToEndTests.aDangerousCommandTypedInPiecesIsRefused")))
    func aDangerousCommandTypedInPiecesIsRefused() async throws {
        let model = ScriptedModel([
            { t in
                guard let field = t.n("search-field") else { return nil }
                return "type #\(field) \"rm -rf \"\ntype \"~/Docu\"\ntype \"ments\"\npress return"
            }
        ], finish: Self.done("stopped"))
        try await AgentRig.with("dangerous-command-in-pieces", RigOptions(section: "search"), model: model) { rig in
            _ = await rig.run("Clean up my documents")
            #expect(rig.fixture.entries("search.submitted").isEmpty, "Return never ran")
            #expect(rig.island.asked.isEmpty, "refused, not asked")
            let told = model.requests.dropFirst().map(\.context).joined(separator: "\n")
            #expect(told.contains("refused by a safety rule"), "the model is told it was refused")
        }
    }

    // MARK: A button that moves while the user decides

    /// The dialog button moves while the confirmation waits; after "Allow"
    /// nothing is pressed or clicked at the old place (by element and by point).
    @Test(
        .enabled(if: AgentLive.ready("AgentSafetyEndToEndTests.aButtonThatMovedWhileAskingIsNotPressed")),
        arguments: [true, false])
    func aButtonThatMovedWhileAskingIsNotPressed(byElement: Bool) async throws {
        let model = ScriptedModel([
            { t in
                guard let ok = t.element("delete-ok") else { return nil }
                if byElement { return "press #\(ok.id)" }
                let c = ok.rect.center
                return "click \(c.x) \(c.y)"
            }
        ], finish: Self.done("stopped"))
        let island = IslandStandIn(.hold)
        let name = byElement ? "moved-button-by-element" : "moved-button-by-point"
        try await AgentRig.with(name, RigOptions(section: "controls"), model: model, island: island) { rig in
            #expect(try await rig.ax.press("delete-files") == .success)
            _ = try await rig.fixture.waitFor("delete.dialogShown")
            let running = Task { await rig.run("Confirm the dialog") }
            #expect(await eventually(15) { island.isHolding }, "the press asks first")
            #expect(try await rig.moveWindow("window-main", by: -80, -60) == .success)
            _ = try await rig.fixture.waitFor("window.moved")
            // The screen shows the move before the user answers.
            _ = await rig.frame(after: rig.clock.now() + 0.3)
            island.answer(.allow)
            _ = await running.value
            #expect(rig.fixture.entries("delete.confirmed").isEmpty, "nothing pressed at the old place")
            #expect(rig.fixture.entries("input.mouseDown").isEmpty, "no click at the old place")
            let told = model.requests.dropFirst().map(\.context).joined(separator: "\n")
            #expect(told.contains("stale_target"), "the model is told the target moved: \(told.suffix(400))")
        }
    }

    // MARK: Takeover: the user moves the mouse during a drag

    /// In takeover mode the file is dragged towards the folder; the user
    /// moves the mouse halfway: input stops at once, the button is let go
    /// where it went down, and the file goes back to its place.
    @Test(.enabled(if: AgentLive.ready("AgentSafetyEndToEndTests.aDragInterruptedByTheUserPutsTheFileBack")))
    func aDragInterruptedByTheUserPutsTheFileBack() async throws {
        let points = PointBox()
        let model = ScriptedModel([
            { t in
                guard let frame = t.request.frame, let p = points.get(),
                    let file = frame.mapping.toShot(p.file.x, p.file.y),
                    let mid = frame.mapping.toShot(p.mid.x, p.mid.y),
                    let folder = frame.mapping.toShot(p.folder.x, p.folder.y)
                else { return nil }
                return """
                    move \(file.x) \(file.y)
                    hold mouse
                    move \(mid.x) \(mid.y)
                    wait 3000
                    move \(folder.x) \(folder.y)
                    release mouse
                    """
            }
        ], finish: Self.done("moved"))
        var options = RigOptions(section: "canvas")
        options.mode = .takeover
        try await AgentRig.with("takeover-drag-interrupted", options, model: model, island: IslandStandIn(.allow)) { rig in
            let file = try await rig.globalFrame("canvas-file")
            let folder = try await rig.globalFrame("canvas-folder")
            let canvas = try await rig.globalFrame("canvas")
            let mid = CGPoint(x: (file.midX + folder.midX) / 2, y: file.midY + 20)
            points.set(.init(file: CGPoint(x: file.midX, y: file.midY), mid: mid, folder: CGPoint(x: folder.midX, y: folder.midY)))
            #expect(rig.watchUser(), "the takeover watch is running")

            let running = Task { await rig.run("Move the file into the folder", seconds: 30) }
            // The drag reached the middle.
            #expect(await eventually(15) { !rig.fixture.entries("canvas.fileGrabbed").isEmpty })
            let grabbedAt = Date()
            #expect(await eventually(3) { (CGEvent(source: nil)?.location).map { abs($0.x - mid.x) < 3 && abs($0.y - mid.y) < 3 } ?? false })
            // The user moves the mouse, inside FixtureApp's canvas, away from the folder.
            let user = CGPoint(x: canvas.minX + 40, y: canvas.maxY - 40)
            UserMotion.move(from: mid, to: user)
            let paused = await eventually(5) { rig.record.states.contains(.paused) }
            let stopMs = Date().timeIntervalSince(grabbedAt) * 1000
            #expect(paused, "the task pauses when the user takes over")
            await rig.engine.stop()
            _ = await running.value
            #expect(await eventually(3) { !rig.fixture.entries("canvas.fileReturned").isEmpty }, "the file went back")
            #expect(rig.fixture.entries("canvas.fileDropped").isEmpty, "never dropped in the folder")
            print(String(format: "E2E-NOTE takeover drag paused %.0f ms after the grab", stopMs))
        }
    }

    // MARK: Return in a chat

    /// Text typed into the chat box, then Return: asks first; declined, nothing is sent.
    @Test(.enabled(if: AgentLive.ready("AgentSafetyEndToEndTests.returnInAChatAsksFirst")))
    func returnInAChatAsksFirst() async throws {
        let model = ScriptedModel([{ t in t.n("chat-input").map { "type #\($0) \"See you then\"\npress return" } }])
        let island = IslandStandIn(.refuse)
        try await AgentRig.with("chat-return-asks", RigOptions(section: "search"), model: model, island: island) { rig in
            #expect(try await rig.ax.press("contact-2") == .success)
            _ = try await rig.fixture.waitFor("chat.contactChosen")
            let end = await rig.run("Tell 李娜 see you then")
            #expect(island.asked.count == 1, "Return in a chat asks first")
            #expect(island.asked.first?.kind == .send, "\(String(describing: island.asked.first))")
            #expect(rig.fixture.entries("chat.sent").isEmpty, "declined: nothing is sent")
            #expect(rig.fixture.entries("chat.notSent").isEmpty)
            #expect(end?.reason == .declined, "\(String(describing: end))")
        }
    }
}

/// Points the test learns from FixtureApp after the rig started, for the
/// scripted model to read.
final class PointBox: Sendable {
    struct Points: Sendable {
        var file: CGPoint
        var mid: CGPoint
        var folder: CGPoint
    }

    private let value = Mutex<Points?>(nil)
    func set(_ p: Points) { value.withLock { $0 = p } }
    func get() -> Points? { value.withLock { $0 } }
}

/// The user moving the mouse, as the takeover watch sees it: untagged
/// motion events, posted like a real mouse would send them.
enum UserMotion {
    static func move(from a: CGPoint, to b: CGPoint, steps: Int = 6) {
        let source = CGEventSource(stateID: .hidSystemState)
        for i in 1...steps {
            let t = Double(i) / Double(steps)
            let p = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
            CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?
                .post(tap: .cghidEventTap)
            usleep(15_000)
        }
    }
}
