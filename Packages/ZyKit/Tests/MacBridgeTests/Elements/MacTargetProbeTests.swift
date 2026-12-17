@testable import AppCore
import Foundation
import Testing

@testable import MacBridge

/// The Mac target probe without touching other apps: how its readings turn
/// into what the safety rules and the command runner see, and that it reads
/// nothing it may not read.
@Suite struct MacTargetProbeTests {
    static let listed = UIElementInfo(
        id: 3, role: "AXButton", title: "Delete", dialog: "Delete 12 files?", layer: .sheet,
        rect: PixelRect(x: 10, y: 20, width: 80, height: 24))

    @Test func theReadersRecheckBecomesTheRunnersRecheck() {
        let entry = ElementEntry(
            info: Self.listed, actionable: true,
            snapshot: ElementSnapshot(role: "AXButton", name: "Delete", frame: [0, 0, 40, 12], enabled: true, pid: 9),
            ref: ElementRef(node: AXNode.application(pid: 9), traits: ElementTraits()))
        if case .found(let e) = MacTargetProbe.recheck(.same(entry), listed: Self.listed) {
            #expect(e.id == 3 && e.title == "Delete")
        } else {
            Issue.record("the same element is found as listed")
        }
        if case .gone = MacTargetProbe.recheck(.stale("element gone"), listed: Self.listed) {} else {
            Issue.record("a vanished element is gone")
        }
        if case .changed(let why) = MacTargetProbe.recheck(.stale("frame changed"), listed: Self.listed) {
            #expect(why == "frame changed")
        } else {
            Issue.record("a moved element is changed, so the runner refuses the old place")
        }
        if case .changed = MacTargetProbe.recheck(.stale("secure field"), listed: Self.listed) {} else {
            Issue.record("a password field is never the same element")
        }
        if case .unknown = MacTargetProbe.recheck(.unknown, listed: Self.listed) {} else {
            Issue.record("an unknown table stays unknown")
        }
    }

    @Test func theFocusKeepsRoleNameDialogAndPlaceButNoValueOfItsOwn() {
        let focused = FocusedElement(
            role: "AXSecureTextField", subrole: "", name: "Password", identifier: "password-field", dialog: "",
            traits: ElementTraits(inWebArea: true, inToolbar: false))
        let info = MacTargetProbe.focusInfo(focused)
        #expect(info.element.role == "AXSecureTextField")
        #expect(info.element.subrole == nil)
        #expect(info.element.name == "Password")
        #expect(info.element.identifier == "password-field")
        #expect(info.element.dialog == nil)
        #expect(info.inWebArea == true && !info.inToolbar)
        #expect(info.value == nil)
        // The rules see it as a password field.
        #expect(SafetyGate.isSecure(info.element))
    }

    /// Values are read only for a browser's address bar (the new-site
    /// check of Return needs the address), never for a password field or
    /// any other field.
    @Test func onlyAnAddressBarHasItsValueRead() {
        let chrome = AppRef(name: "Google Chrome", bundleID: "com.google.Chrome", pid: 7)
        let notes = AppRef(name: "Notes", bundleID: "com.apple.Notes", pid: 8)
        func info(_ role: String, name: String = "", id: String = "", toolbar: Bool = false, web: Bool = false) -> FocusInfo {
            MacTargetProbe.focusInfo(
                FocusedElement(
                    role: role, name: name, identifier: id, traits: ElementTraits(inWebArea: web, inToolbar: toolbar)))
        }
        #expect(MacTargetProbe.readsValue(info("AXTextField", name: "Address and search bar"), app: chrome))
        #expect(MacTargetProbe.readsValue(info("AXTextField", toolbar: true), app: chrome))
        #expect(!MacTargetProbe.readsValue(info("AXTextField", toolbar: true, web: true), app: chrome))
        #expect(!MacTargetProbe.readsValue(info("AXTextField", name: "Message"), app: chrome))
        #expect(!MacTargetProbe.readsValue(info("AXTextField", toolbar: true), app: notes))
        #expect(!MacTargetProbe.readsValue(info("AXSecureTextField", name: "Address and search bar", toolbar: true), app: chrome))
        #expect(!MacTargetProbe.readsValue(info("AXTextArea", name: "Address and search bar"), app: chrome))
    }

    @Test func aPidOfAnotherAppIsNotTheNamedApp() {
        let t = TargetProcess(pid: 9, startedAt: Date(), bundleID: "com.example.fixture")
        #expect(MacTargetProbe.sameApp(AppRef(name: "Fixture", bundleID: "com.example.fixture", pid: 9), t))
        #expect(!MacTargetProbe.sameApp(AppRef(name: "Other", bundleID: "com.example.other", pid: 9), t))
        #expect(MacTargetProbe.sameApp(AppRef(name: "Fixture", bundleID: nil, pid: 9), t))
    }

    @Test func pointRectanglesAreClippedToTheScreenshot() {
        let m = Mapping(shotW: 1000, shotH: 500, display: DisplayGeometry(id: 1, x: 100, y: 0, widthPt: 2000, heightPt: 1000, scale: 2))
        #expect(MacTargetProbe.pixelRect(CGRect(x: 300, y: 100, width: 200, height: 40), mapping: m) == PixelRect(x: 100, y: 50, width: 100, height: 20))
        #expect(MacTargetProbe.pixelRect(CGRect(x: 0, y: -40, width: 200, height: 60), mapping: m) == PixelRect(x: 0, y: 0, width: 50, height: 10))
        #expect(MacTargetProbe.pixelRect(CGRect(x: 5000, y: 0, width: 10, height: 10), mapping: m) == nil)
    }

    /// Without Accessibility, with no target, or with this process as the
    /// target, nothing is read: every answer is "unknown".
    @Test func nothingIsReadWithoutPermissionOrAReadableTarget() async {
        let me = ProcessLookup.target(pid: getpid())!
        let table = ElementTable(id: "e1", frameSeq: 1, items: [3: Self.listed], truncated: false)
        let frame = Frame(
            seq: 1, jpeg: Data(), width: 100, height: 100, capturedAt: 0,
            mapping: Mapping(shotW: 100, shotH: 100, display: DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 100, heightPt: 100, scale: 1)),
            changed: nil, windowCount: 1, frontApp: nil)

        let untrusted = MacTargetProbe(reader: AXWorker(trusted: { false }), ownPID: 1, trusted: { false })
        await untrusted.setTarget(me)
        #expect(await untrusted.focus() == nil)
        #expect(await untrusted.element(atX: 5, y: 5, frame: frame) == nil)
        if case .unknown = await untrusted.reread(Self.listed, in: table) {} else { Issue.record("unknown without permission") }

        let own = MacTargetProbe(reader: AXWorker(trusted: { true }), trusted: { true })
        #expect(await own.focus() == nil)  // no target yet
        await own.setTarget(me)  // this very process is never read
        #expect(await own.focus() == nil)
        #expect(await own.element(atX: 5, y: 5, frame: frame) == nil)

        let neverLook = MacTargetProbe(reader: AXWorker(trusted: { true }), neverRead: ["com.example.secret"], ownPID: 1, trusted: { true })
        await neverLook.setTarget(TargetProcess(pid: me.pid, startedAt: me.startedAt, bundleID: "com.example.secret"))
        #expect(await neverLook.focus() == nil)
        #expect(await neverLook.element(atX: 5, y: 5, frame: frame) == nil)
    }

    @Test func resolvingTheRoundsAppMakesItTheTarget() async {
        let me = ProcessLookup.target(pid: getpid())!
        let probe = MacTargetProbe(reader: AXWorker(), ownPID: 1, trusted: { false })
        // Through the protocol, as the task loop calls it.
        let asProbe: any TargetProbe = probe
        let found = await asProbe.process(for: AppRef(name: "Tests", bundleID: me.bundleID, pid: me.pid))
        #expect(found == me, "\(String(describing: found)) vs \(me)")
        #expect(await probe.currentTarget == me)
        // A pid that names another app is not taken.
        #expect(await probe.process(for: AppRef(name: "Other", bundleID: "com.example.not-this", pid: me.pid)) == nil || me.bundleID == nil)
    }
}
