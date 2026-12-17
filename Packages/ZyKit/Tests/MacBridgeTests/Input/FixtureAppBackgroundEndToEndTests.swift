import AppKit
import ApplicationServices
import Foundation
import LegacyCapture
import TestSupport
import Testing

@testable import AppCore
@testable import MacBridge

/// Background mode against the real FixtureApp: started as its own process,
/// never activated, so whatever app the user has in front stays in front.
/// Clicks, text and scrolls go to the FixtureApp process only; the action
/// log shows what arrived. Nothing is captured.
///
/// Live: runs only with `ZY_LIVE_TESTS=1` (it opens windows and posts input
/// to FixtureApp), `ZY_FIXTURE_APP` set (scripts/e2e.sh) and Accessibility.
@Suite(.serialized, .liveExclusive) struct FixtureAppBackgroundEndToEndTests {
    static let reason: String? = {
        let reason =
            FixtureAppSession.unavailableReason
            ?? (CGPreflightPostEventAccess() ? nil : "this process may not post input events (Accessibility)")
        if let reason { printSkipped("FixtureAppBackgroundEndToEndTests", reason: reason) }
        return reason
    }()

    static var available: Bool { reason == nil }

    static func launch(section: String) async throws -> FixtureAppSession {
        let app = try #require(FixtureAppSession.appURL)
        return try await FixtureAppSession(app: app, section: section)
    }

    /// The frame (global points) of FixtureApp's element `id`.
    func frame(_ ax: FixtureAX, _ id: String) async throws -> CGRect {
        let e = try await ax.waitForElement(id)
        return try #require(AXHandle(e).frame, "\(id) has no frame")
    }

    /// The mapping of the display showing `p`, as a whole-screen share sees it.
    func mapping(at p: CGPoint) throws -> Mapping {
        Displays.mapping(for: try #require(Displays.containing(p)))
    }

    func click(_ p: CGPoint, _ m: Mapping) throws -> Command {
        let s = try #require(m.toShot(p.x, p.y))
        return .click(x: s.x, y: s.y, button: .left, count: 1)
    }

    func run(
        _ backend: MacInputBackend, _ command: Command, _ fixture: FixtureAppSession, mapping: Mapping,
        table: ElementTable? = nil
    ) async throws -> ActionResult {
        let target = try #require(ProcessLookup.target(pid: fixture.pid))
        let (line, permit) = InputTesting.permitted(command, target: target)
        return await backend.perform(
            line, permit: permit, target: target, frame: InputTesting.frame(mapping), table: table, mode: .background,
            axOnly: false)
    }

    func backend(_ poster: CountingPoster, stop: InputStopSignal) -> MacInputBackend {
        MacInputBackend(environment: InputEnvironment(clock: SystemSessionClock(), stop: stop, poster: poster))
    }

    /// The user's front app is not FixtureApp, nothing went to the system
    /// event stream, and no event with our tag reached the session.
    func expectUntouched(
        since before: BackgroundInputEndToEndTests.UserState, _ fixture: FixtureAppSession, poster: CountingPoster,
        watch: TaggedEventWatch?
    ) {
        let now = BackgroundInputEndToEndTests.UserState.now
        #expect(poster.systemEvents == 0)
        #expect(now.frontmost != fixture.pid)
        if let watch {
            #expect(watch.tagged == 0, "events with our tag reached the session event stream")
        } else {
            #expect(now == before)
        }
        if now != before { print("note: front app or pointer changed by other software during the test: \(before) -> \(now)") }
    }

    @Test(.enabled(if: available))
    func formClickTypeAndSubmitWithAnotherAppInFront() async throws {
        let fixture = try await Self.launch(section: "form")
        defer { fixture.terminate() }
        let ax = FixtureAX(pid: fixture.pid)
        let before = BackgroundInputEndToEndTests.UserState.now
        let watch = TaggedEventWatch()
        defer { watch?.stop() }
        let stop = InputStopSignal()
        let poster = CountingPoster(stop: stop)
        let backend = backend(poster, stop: stop)

        let name = try await frame(ax, "form-name")
        let m = try mapping(at: CGPoint(x: name.midX, y: name.midY))
        var r = try await run(backend, try click(CGPoint(x: name.midX, y: name.midY), m), fixture, mapping: m)
        #expect(r.ok && r.via == .accessibility, "\(r)")
        r = try await run(backend, .type("张伟 Zoë"), fixture, mapping: m)
        #expect(r.ok, "\(r)")
        #expect(try await ax.title("form-name") == "张伟 Zoë")

        let submit = try await frame(ax, "form-submit")
        r = try await run(backend, try click(CGPoint(x: submit.midX, y: submit.midY), m), fixture, mapping: m)
        #expect(r.ok && r.via == .accessibility, "\(r)")
        let submitted = try await fixture.waitFor("form.submitted")
        #expect(submitted["name"]?.string == "张伟 Zoë")
        #expect(fixture.entries("form.submitted").count == 1)
        expectUntouched(since: before, fixture, poster: poster, watch: watch)
    }

    /// A click on a list row selects it through accessibility (AppKit
    /// tables ignore a press sent to an app that is not active); the scroll
    /// arrives as an event. Both reach FixtureApp only.
    @Test(.enabled(if: available))
    func listRowClickSelectsItAndScrollArrivesAsAnEventForFixtureAppOnly() async throws {
        let fixture = try await Self.launch(section: "list")
        defer { fixture.terminate() }
        let ax = FixtureAX(pid: fixture.pid)
        let before = BackgroundInputEndToEndTests.UserState.now
        let watch = TaggedEventWatch()
        defer { watch?.stop() }
        let stop = InputStopSignal()
        let poster = CountingPoster(stop: stop)
        let backend = backend(poster, stop: stop)

        let list = try await frame(ax, "long-list")
        let row = CGPoint(x: list.minX + 60, y: list.minY + 33)  // second row
        let m = try mapping(at: row)
        var r = try await run(backend, try click(row, m), fixture, mapping: m)
        #expect(r.ok && r.via == .accessibility, "\(r)")
        let selected = try await fixture.waitFor("list.selected")
        #expect(selected["row"]?.int == 2)
        #expect(fixture.entries("input.mouseDown").isEmpty)

        let s = try #require(m.toShot(row.x, row.y + 100))
        r = try await run(backend, .scroll(x: s.x, y: s.y, dx: 0, dy: -5), fixture, mapping: m)
        #expect(r.ok && r.via == .events, "\(r)")
        _ = try await fixture.waitFor("input.scroll")
        expectUntouched(since: before, fixture, poster: poster, watch: watch)
    }

    @Test(.enabled(if: available))
    func numberedElementsWorkWithTheWholeScreenShared() async throws {
        let fixture = try await Self.launch(section: "search")
        defer { fixture.terminate() }
        let ax = FixtureAX(pid: fixture.pid)
        let before = BackgroundInputEndToEndTests.UserState.now
        let stop = InputStopSignal()
        let poster = CountingPoster(stop: stop)
        let backend = backend(poster, stop: stop)

        let field = try await frame(ax, "search-field")
        let button = try await frame(ax, "search-button")
        let m = try mapping(at: CGPoint(x: field.midX, y: field.midY))
        func rect(_ r: CGRect) throws -> PixelRect { try #require(AXElementLocator.pixelRect(r, mapping: m)) }
        let table = ElementTable(
            id: "t1", frameSeq: 1,
            items: [
                1: UIElementInfo(id: 1, role: "AXTextField", identifier: "search-field", rect: try rect(field)),
                2: UIElementInfo(id: 2, role: "AXButton", title: "Search", identifier: "search-button", rect: try rect(button)),
            ], truncated: false, width: m.shotW, height: m.shotH)
        var r = try await run(
            backend, .typeElement(ElementRef(number: 1, table: "t1"), text: "Jev"), fixture, mapping: m, table: table)
        #expect(r.ok, "\(r)")
        r = try await run(backend, .pressElement(ElementRef(number: 2, table: "t1")), fixture, mapping: m, table: table)
        #expect(r.ok && r.via == .accessibility, "\(r)")
        let searched = try await fixture.waitFor("search.submitted")
        #expect(searched["query"]?.string == "Jev")
        #expect(searched["via"]?.string == "button")
        expectUntouched(since: before, fixture, poster: poster, watch: nil)
    }

    @Test(.enabled(if: available))
    func withoutAPermitInExplainModeOrAfterAStopNothingReachesFixtureApp() async throws {
        let fixture = try await Self.launch(section: "search")
        defer { fixture.terminate() }
        let ax = FixtureAX(pid: fixture.pid)
        let stop = InputStopSignal()
        let backend = backend(CountingPoster(stop: stop), stop: stop)
        let target = try #require(ProcessLookup.target(pid: fixture.pid))
        let button = try await frame(ax, "search-button")
        let m = try mapping(at: CGPoint(x: button.midX, y: button.midY))
        let press = try click(CGPoint(x: button.midX, y: button.midY), m)
        let frame = InputTesting.frame(m)

        let (line, permit) = InputTesting.permitted(press, target: target)
        try permit.redeem(for: line, target: target, mode: .background)
        var r = await backend.perform(line, permit: permit, target: target, frame: frame, table: nil, mode: .background, axOnly: false)
        #expect(r.code == .permitRejected)
        let (l2, p2) = InputTesting.permitted(press, target: target)
        r = await backend.perform(l2, permit: p2, target: target, frame: frame, table: nil, mode: .guide, axOnly: false)
        #expect(r.code == .modeForbidsInput)
        backend.stop()
        r = try await run(backend, press, fixture, mapping: m)
        #expect(r.code == .cancelled)
        try await Task.sleep(for: .milliseconds(400))
        #expect(fixture.entries("search.submitted").isEmpty)
        #expect(fixture.entries().filter { $0.kind.hasPrefix("input.") }.isEmpty)
    }
}
