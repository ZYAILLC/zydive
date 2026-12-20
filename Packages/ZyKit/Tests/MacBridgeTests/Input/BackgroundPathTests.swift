import ApplicationServices
import CoreGraphics
import Foundation
import Synchronization
import TestSupport
import Testing

@testable import AppCore
@testable import MacBridge

/// The background path over a fake accessibility tree: accessibility first,
/// then events sent to the target process only, never twice. Nothing real
/// is opened, clicked or typed into.
@Suite struct BackgroundPathTests {
    let pid = InputTesting.fakeTarget.pid

    /// A window with a button, a text field, a plain view without actions
    /// and a scroll area, in global points (the square mapping puts pixel
    /// (x, y) at global (x + 0.5, y + 0.5)).
    func tree() -> (app: FakeApp, button: FakeInputNode, field: FakeInputNode, pad: FakeInputNode, list: FakeInputNode) {
        let app = FakeApp()
        let window = app.window(CGRect(x: 0, y: 0, width: 600, height: 600))
        let button = window.add(.button("ok", CGRect(x: 100, y: 100, width: 80, height: 30)))
        let field = window.add(.textField("name", CGRect(x: 200, y: 100, width: 200, height: 24)))
        let pad = window.add(FakeInputNode("AXGroup", frame: CGRect(x: 100, y: 200, width: 100, height: 100)))
        pad.identifier = "pad"
        let list = window.add(FakeInputNode("AXScrollArea", frame: CGRect(x: 300, y: 200, width: 200, height: 300)))
        list.identifier = "list"
        list.scrollBars = (v: 0.5, h: nil)
        return (app, button, field, pad, list)
    }

    func click(_ x: Int, _ y: Int) -> Command { .click(x: x, y: y, button: .left, count: 1) }

    @Test func aClickOnAButtonPressesItThroughAccessibilityAndSendsNoEvent() async {
        let t = tree()
        let poster = RecordingPoster()
        let backend = InputTesting.axBackend(t.app, poster: poster)
        let r = await InputTesting.run(backend, click(140, 115))
        #expect(r.ok && r.via == .accessibility)
        #expect(t.app.actionsDone == ["AXPress ok"])
        #expect(poster.count == 0)
    }

    @Test func aPressWithoutAnswerIsNeverRepeatedWithEvents() async {
        let t = tree()
        t.button.pressOutcome = .ambiguous
        let poster = RecordingPoster()
        let backend = InputTesting.axBackend(t.app, poster: poster)
        let r = await InputTesting.run(backend, click(140, 115))
        #expect(r.ok && r.via == .accessibility)
        #expect(t.app.actionsDone == ["AXPress ok"] && poster.count == 0)
    }

    @Test func aRefusedPressFallsBackToEventsForTheTargetProcessOnly() async {
        let t = tree()
        t.button.pressOutcome = .refused
        let poster = RecordingPoster()
        let backend = InputTesting.axBackend(t.app, poster: poster)
        let r = await InputTesting.run(backend, click(140, 115))
        #expect(r.ok && r.via == .events)
        #expect(poster.log.map(\.event.kind) == [.mouseMove, .mouseDown, .mouseUp])
        #expect(poster.log.allSatisfy { $0.target == .process(pid) })
    }

    @Test func aPlainViewGetsEventsSentToTheProcess() async {
        let t = tree()
        let poster = RecordingPoster()
        let backend = InputTesting.axBackend(t.app, poster: poster)
        let r = await InputTesting.run(backend, click(150, 250))
        #expect(r.ok && r.via == .events)
        #expect(t.app.actionsDone.isEmpty)
        #expect(poster.log.allSatisfy { $0.target == .process(pid) })
        // axOnly: nothing is clicked when accessibility cannot do it.
        let only = await InputTesting.run(backend, click(150, 250), axOnly: true)
        #expect(only.code == .accessibilityFailed)
        #expect(poster.count == 3)
    }

    /// A table row with its text inside, as AppKit lists report them.
    func rowTree(selectable: Bool) -> (app: FakeApp, row: FakeInputNode) {
        let app = FakeApp()
        let window = app.window(CGRect(x: 0, y: 0, width: 600, height: 600))
        let table = window.add(FakeInputNode("AXTable", frame: CGRect(x: 100, y: 100, width: 300, height: 200)))
        let row = table.add(FakeInputNode("AXRow", frame: CGRect(x: 100, y: 124, width: 300, height: 24)))
        row.identifier = "row2"
        if selectable { row.settable = [kAXSelectedAttribute] }
        let cell = row.add(FakeInputNode("AXCell", frame: CGRect(x: 101, y: 125, width: 298, height: 22)))
        cell.add(FakeInputNode("AXStaticText", frame: CGRect(x: 104, y: 126, width: 200, height: 20)))
        return (app, row)
    }

    /// AppKit tables ignore a press sent to an app that is not active, so a
    /// click on a row selects it through accessibility, with no event.
    @Test func aClickOnATableRowSelectsItThroughAccessibilityAndSendsNoEvent() async {
        let t = rowTree(selectable: true)
        let poster = RecordingPoster()
        let backend = InputTesting.axBackend(t.app, poster: poster)
        let r = await InputTesting.run(backend, click(150, 135))
        #expect(r.ok && r.via == .accessibility, "\(r)")
        #expect(t.app.actionsDone == ["select row2"])
        #expect(poster.count == 0)
    }

    @Test func aRowThatCannotBeSelectedOrRefusesGetsEvents() async {
        for (selectable, outcome) in [(false, AXOutcome.done), (true, .refused)] {
            let t = rowTree(selectable: selectable)
            t.row.selectOutcome = outcome
            let poster = RecordingPoster()
            let backend = InputTesting.axBackend(t.app, poster: poster)
            let r = await InputTesting.run(backend, click(150, 135))
            #expect(r.ok && r.via == .events, "\(r)")
            #expect(poster.log.map(\.event.kind) == [.mouseMove, .mouseDown, .mouseUp])
            #expect(poster.log.allSatisfy { $0.target == .process(pid) })
        }
    }

    @Test func clickingAFieldFocusesItAndTextIsWrittenOnceThroughAccessibility() async {
        let t = tree()
        let poster = RecordingPoster()
        let backend = InputTesting.axBackend(t.app, poster: poster)
        var r = await InputTesting.run(backend, click(250, 110))
        #expect(r.ok && r.via == .accessibility)
        r = await InputTesting.run(backend, .type("你好，世界 Zoë"))
        #expect(r.ok && r.via == .accessibility)
        r = await InputTesting.run(backend, .type("！"))
        #expect(r.ok)
        #expect(t.field.text == "你好，世界 Zoë！")
        #expect(t.app.actionsDone == ["focus name", "write AXSelectedText name", "write AXSelectedText name"])
        #expect(poster.count == 0)
    }

    @Test func anAcceptedWriteThatDoesNotShowIsReportedAndNeverTypedAgain() async {
        let t = tree()
        t.field.writesApply = false
        t.app.focusedNode = t.field
        let poster = RecordingPoster()
        let backend = InputTesting.axBackend(t.app, poster: poster)
        let r = await InputTesting.run(backend, .type("only once"))
        #expect(r.code == .replacementUnverified)
        // Both writes changed nothing; no keys.
        #expect(t.app.actionsDone == ["write AXSelectedText name", "write AXValue name"])
        #expect(poster.count == 0 && t.field.text == "")
    }

    /// A field in a toolbar (a browser's address bar) with the app that types what it is sent.
    func toolbarField(typing: Bool) -> (app: FakeApp, field: FakeInputNode, backend: MacInputBackend, poster: FakeAppPoster) {
        let app = FakeApp()
        let window = app.window(CGRect(x: 0, y: 0, width: 600, height: 600))
        let toolbar = window.add(FakeInputNode("AXToolbar", frame: CGRect(x: 0, y: 0, width: 600, height: 40)))
        let group = toolbar.add(FakeInputNode("AXGroup", frame: CGRect(x: 100, y: 5, width: 400, height: 30)))
        let field = group.add(.textField("address", CGRect(x: 100, y: 5, width: 400, height: 30)))
        app.focusedNode = field
        let stop = InputStopSignal()
        let poster = FakeAppPoster(stop: stop) { e in
            guard typing, e.kind == .unicode else { return }
            let old = field.text ?? ""
            let r = field.range ?? NSRange(location: old.utf16.count, length: 0)
            field.text = (old as NSString).replacingCharacters(in: r, with: e.text ?? "")
            field.range = NSRange(location: (field.text ?? "").utf16.count, length: 0)
        }
        return (app, field, InputTesting.axBackend(app, stop: stop, poster: poster), poster)
    }

    /// Chrome shows text written to its address bar through accessibility
    /// but does not load it on Return; keys are what it takes as typed.
    @Test func aToolbarFieldIsTypedWithKeysNotWritten() async {
        let t = toolbarField(typing: true)
        let r = await InputTesting.run(t.backend, .type("https://example.com"))
        #expect(r.ok && r.via == .events)
        #expect(t.field.text == "https://example.com")
        #expect(!t.app.actionsDone.contains { $0.hasPrefix("write") })
        // A field in a page is still written, even under a toolbar.
        #expect(BackgroundInput.inToolbar(t.field))
        let page = FakeInputNode("AXWebArea")
        (t.field.parentNode?.parentNode)?.add(page)
        #expect(!BackgroundInput.inToolbar(page.add(.textField("q", .zero))))
    }

    @Test func aToolbarFieldThatIgnoresKeysIsWritten() async {
        let t = toolbarField(typing: false)
        let r = await InputTesting.run(t.backend, .type("report"))
        #expect(r.ok && r.via == .accessibility)
        #expect(t.field.text == "report")
        #expect(t.poster.log.contains { $0.event.kind == .unicode })
    }

    @Test func selectAllThenTypeReplacesAToolbarFieldWithKeys() async {
        for typing in [true, false] {
            let t = toolbarField(typing: typing)
            t.field.text = "old address"
            #expect(await InputTesting.run(t.backend, .press(keys: ["cmd", "a"])).ok)
            let r = await InputTesting.run(t.backend, .type("https://example.com"))
            #expect(r.ok && r.via == (typing ? .events : .accessibility))
            #expect(t.field.text == "https://example.com")
        }
    }

    @Test func aFieldWithoutWritesGetsUnicodeKeysChineseIncludedExactlyOnce() async {
        let t = tree()
        t.field.settable = [kAXFocusedAttribute]
        t.app.focusedNode = t.field
        let field = t.field
        let stop = InputStopSignal()
        // The app types what each Unicode key event carries.
        let poster = FakeAppPoster(stop: stop) { e in
            if e.kind == .unicode { field.text = (field.text ?? "") + (e.text ?? "") }
        }
        let backend = InputTesting.axBackend(t.app, stop: stop, poster: poster)
        let text = "张伟 发来 a long message, 再见 🍎"
        let r = await InputTesting.run(backend, .type(text))
        #expect(r.ok && r.via == .events)
        #expect(field.text == text)
        let chunks = poster.log.filter { $0.event.kind == .unicode }
        #expect(chunks.map { $0.event.text ?? "" }.joined() == text)
        // Characters go as Unicode strings, never as key codes an input method could compose.
        #expect(chunks.allSatisfy { $0.event.keyCode == nil && $0.target == .process(pid) })
        #expect(!poster.log.contains { $0.event.kind == .keyDown })
    }

    @Test func keysTheAppIgnoresNeedTakeoverAndAreSentOnce() async {
        let t = tree()
        t.field.settable = [kAXFocusedAttribute]
        t.field.text = "fixed"
        t.app.focusedNode = t.field
        let poster = RecordingPoster()
        let backend = InputTesting.axBackend(t.app, poster: poster)
        let r = await InputTesting.run(backend, .type("abc"))
        #expect(r.code == .needsTakeover && r.via == .events)
        #expect(poster.log.compactMap(\.event.text).joined() == "abc")
        #expect(t.field.text == "fixed")
    }

    @Test func keysThatLandSomewhereElseAreNotTypedAgain() async {
        let t = tree()
        t.field.settable = [kAXFocusedAttribute]
        t.app.focusedNode = t.field
        let field = t.field
        let poster = FakeAppPoster(stop: InputStopSignal()) { e in
            if e.kind == .unicode { field.text = "autocorrected" }
        }
        let backend = InputTesting.axBackend(t.app, poster: poster)
        let r = await InputTesting.run(backend, .type("abc"))
        #expect(r.code == .replacementUnverified)
        #expect(poster.log.filter { $0.event.kind == .unicode }.count == 1)
    }

    @Test func selectAllIsCheckedInTheFieldAndTheNextTextReplacesIt() async {
        let t = tree()
        t.field.text = "旧名字"
        t.app.focusedNode = t.field
        let poster = RecordingPoster()
        let backend = InputTesting.axBackend(t.app, poster: poster)
        var r = await InputTesting.run(backend, .press(keys: ["cmd", "a"]))
        #expect(r.ok && r.via == .accessibility)
        #expect(t.field.range == NSRange(location: 0, length: 3))
        r = await InputTesting.run(backend, .type("新名字"))
        #expect(r.ok && r.via == .accessibility)
        #expect(t.field.text == "新名字")
        #expect(poster.count == 0)
        // The selection was for that one command only: the next text appends.
        r = await InputTesting.run(backend, .type("！"))
        #expect(t.field.text == "新名字！")
    }

    @Test func returnConfirmsThroughAccessibilityWhenTheFocusOffersIt() async {
        let t = tree()
        t.field.actions = [kAXConfirmAction]
        t.app.focusedNode = t.field
        let poster = RecordingPoster()
        let backend = InputTesting.axBackend(t.app, poster: poster)
        let r = await InputTesting.run(backend, .press(keys: ["return"]))
        #expect(r.ok && r.via == .accessibility)
        #expect(t.app.actionsDone == ["AXConfirm name"] && poster.count == 0)
        // Without it, the key goes to the process.
        t.field.actions = []
        let keyed = await InputTesting.run(backend, .press(keys: ["return"]))
        #expect(keyed.ok && keyed.via == .events)
        #expect(poster.log.map(\.event.kind) == [.keyDown, .keyUp])
        #expect(poster.log.allSatisfy { $0.target == .process(pid) })
    }

    @Test func aScrollThatMovesNothingNeedsTakeover() async {
        let t = tree()
        let poster = RecordingPoster()
        let backend = InputTesting.axBackend(t.app, poster: poster)
        let r = await InputTesting.run(backend, .scroll(x: 400, y: 300, dx: 0, dy: -5))
        #expect(r.code == .needsTakeover)
        #expect(poster.log.filter { $0.event.kind == .scroll }.count == 1)
    }

    @Test func aScrollTheAppFollowsSucceeds() async {
        let t = tree()
        let list = t.list
        let poster = FakeAppPoster(stop: InputStopSignal()) { e in
            if e.kind == .scroll { list.scrollBars = (v: 0.6, h: nil) }
        }
        let backend = InputTesting.axBackend(t.app, poster: poster)
        let r = await InputTesting.run(backend, .scroll(x: 400, y: 300, dx: 0, dy: -5))
        #expect(r.ok && r.via == .events)
        #expect(poster.log.allSatisfy { $0.target == .process(pid) })
    }

    @Test func aCoveredButtonIsNotPressedEvenThroughAccessibility() async {
        let t = tree()
        let poster = RecordingPoster()
        let windows = [
            WindowInfo(id: 2, ownerPID: 4242, ownerName: "Other", bounds: CGRect(x: 90, y: 90, width: 60, height: 60)),
            WindowInfo(id: 7, ownerPID: pid, bounds: CGRect(x: 0, y: 0, width: 600, height: 600)),
        ]
        let backend = InputTesting.axBackend(t.app, poster: poster, windows: windows)
        let r = await InputTesting.run(backend, click(120, 115))
        #expect(r.code == .occluded)
        #expect(t.app.actionsDone.isEmpty && poster.count == 0)
        // The visible part of the same button still works.
        #expect(await InputTesting.run(backend, click(170, 115)).ok)
        #expect(t.app.actionsDone == ["AXPress ok"])
    }

    @Test func openingAnAppInTheBackgroundNeverBringsItForward() async {
        let opener = RecordingOpener()
        let backend = InputTesting.axBackend(tree().app, opener: opener)
        let r = await InputTesting.run(backend, .open("Notes"))
        #expect(r.ok && r.via == .launch)
        #expect(opener.calls == [RecordingOpener.Call(name: "Notes", activate: false)])
    }
}

/// `#N` commands: the element is found again in the target app and checked
/// against its table row; the share scope does not matter (the target
/// process is the same in both).
@Suite struct ElementCommandTests {
    let pid = InputTesting.fakeTarget.pid

    func tree() -> (app: FakeApp, button: FakeInputNode, field: FakeInputNode, label: FakeInputNode) {
        let app = FakeApp()
        let window = app.window(CGRect(x: 0, y: 0, width: 600, height: 600))
        let button = window.add(.button("send", CGRect(x: 100, y: 100, width: 80, height: 30)))
        let field = window.add(.textField("to", CGRect(x: 200, y: 100, width: 200, height: 24)))
        let label = window.add(FakeInputNode("AXStaticText", frame: CGRect(x: 100, y: 200, width: 100, height: 20)))
        label.identifier = "hint"
        return (app, button, field, label)
    }

    func table(id: String = "t1") -> ElementTable {
        ElementTable(
            id: id, frameSeq: 1,
            items: [
                1: UIElementInfo(id: 1, role: "AXButton", title: "send", identifier: "send", rect: PixelRect(x: 100, y: 100, width: 80, height: 30)),
                2: UIElementInfo(id: 2, role: "AXTextField", identifier: "to", rect: PixelRect(x: 200, y: 100, width: 200, height: 24)),
                3: UIElementInfo(id: 3, role: "AXStaticText", identifier: "hint", rect: PixelRect(x: 100, y: 200, width: 100, height: 20)),
                4: UIElementInfo(id: 4, role: "AXCheckBox", title: "send", rect: PixelRect(x: 100, y: 100, width: 80, height: 30)),
                5: UIElementInfo(id: 5, role: "AXButton", title: "send", identifier: "send", rect: PixelRect(x: 100, y: 160, width: 80, height: 30)),
            ], truncated: false, width: 1000, height: 1000)
    }

    func ref(_ n: Int, _ table: String = "t1") -> AppCore.ElementRef { AppCore.ElementRef(number: n, table: table) }

    @Test func pressAndTypeByNumberGoThroughAccessibility() async {
        let t = tree()
        let poster = RecordingPoster()
        let backend = InputTesting.axBackend(t.app, poster: poster)
        var r = await InputTesting.run(backend, .typeElement(ref(2), text: "张伟"), table: table())
        #expect(r.ok && r.via == .accessibility)
        r = await InputTesting.run(backend, .pressElement(ref(1)), table: table())
        #expect(r.ok && r.via == .accessibility)
        #expect(t.field.text == "张伟")
        #expect(t.app.actionsDone == ["focus to", "write AXSelectedText to", "AXPress send"])
        #expect(poster.count == 0)
    }

    @Test func anElementWithoutThePressActionIsClickedAtItsCentreInTheTargetOnly() async {
        let t = tree()
        let poster = RecordingPoster()
        let backend = InputTesting.axBackend(t.app, poster: poster)
        let r = await InputTesting.run(backend, .pressElement(ref(3)), table: table())
        #expect(r.ok && r.via == .events)
        let down = poster.log.first { $0.event.kind == .mouseDown }
        #expect(down?.event.x == 150.5 && down?.event.y == 210.5)
        #expect(poster.log.allSatisfy { $0.target == .process(pid) })
        let only = await InputTesting.run(backend, .pressElement(ref(3)), table: table(), axOnly: true)
        #expect(only.code == .accessibilityFailed && poster.count == 3)
    }

    @Test func aChangedMovedOrUnknownElementIsNotActedOn() async {
        let t = tree()
        let poster = RecordingPoster()
        let backend = InputTesting.axBackend(t.app, poster: poster)
        #expect(await InputTesting.run(backend, .pressElement(ref(4)), table: table()).code == .staleTarget)
        let moved = await InputTesting.run(backend, .pressElement(ref(5)), table: table())
        #expect(moved.code == .staleTarget || moved.code == .notFound)
        #expect(await InputTesting.run(backend, .pressElement(ref(1, "t0")), table: table()).code == .staleTarget)
        #expect(await InputTesting.run(backend, .pressElement(ref(9)), table: table()).code == .notFound)
        #expect(await InputTesting.run(backend, .pressElement(ref(1)), table: nil).code == .notFound)
        #expect(t.app.actionsDone.isEmpty && poster.count == 0)
    }

    @Test func anElementOfAnotherProcessIsNeverPressed() async {
        let t = tree()
        t.button.pid = 4242
        let backend = InputTesting.axBackend(t.app)
        let r = await InputTesting.run(backend, .pressElement(ref(1)), table: table())
        #expect(!r.ok)
        #expect(t.app.actionsDone.isEmpty)
    }
}

/// Records what `open` asked for.
final class RecordingOpener: AppOpening, Sendable {
    struct Call: Equatable, Sendable {
        let name: String
        let activate: Bool
    }

    private let log = Mutex<[Call]>([])
    var calls: [Call] { log.withLock { $0 } }

    /// What `bundleID(for:)` answers, by name.
    let apps: [String: String]

    init(apps: [String: String] = [:]) { self.apps = apps }

    func open(_ name: String, activate: Bool) async -> OpenOutcome {
        log.withLock { $0.append(Call(name: name, activate: activate)) }
        return .opened(bundleID: apps[name] ?? "com.example.notes")
    }

    func bundleID(for name: String) async -> String? { apps[name] }
}
