import AppCore
import ApplicationServices
import Foundation
import MacBridge
import TestSupport
import Testing

/// Real accessibility reads of windows the tests open themselves: FixtureApp
/// and a probe window with more than 150 elements. No input events are
/// posted; values are set and buttons pressed through accessibility on the
/// test's own process only. Run with `ZY_LIVE_TESTS=1 scripts/e2e.sh`.
@Suite(.serialized, .liveExclusive) struct ElementReadEndToEndTests {
    static func launchFixture(section: String) async throws -> FixtureAppSession {
        let app = try #require(FixtureAppSession.appURL)
        return try await FixtureAppSession(app: app, section: section)
    }

    /// FixtureApp's controls: its three windows are read, the password field
    /// (with a typed value) never; the open delete sheet comes first with its
    /// text as dialog context; the read is timed.
    @Test(.enabled(if: LiveElements.ready("ElementReadEndToEndTests.fixtureAppControlsAreReadWithoutThePasswordField", fixture: true)))
    func fixtureAppControlsAreReadWithoutThePasswordField() async throws {
        let fixture = try await Self.launchFixture(section: "controls")
        defer { fixture.terminate() }
        let ax = FixtureAX(pid: fixture.pid)
        let target = try #require(ProcessLookup.target(pid: fixture.pid))
        let secret = LiveElements.marker()
        #expect(try await ax.setValue("password-field", secret) == .success)
        _ = try await fixture.waitFor("password.changed")

        let worker = AXWorker()
        let (read, table) = try await LiveElements.read(worker, target) { t in
            t.ordered.contains { $0.identifier == "delete-files" } && t.ordered.contains { $0.identifier == "chat-input" }
        }
        let listed = table.ordered
        #expect(!listed.contains { $0.identifier == "password-field" })
        #expect(!listed.contains(where: LiveElements.isSecure))
        #expect(!LiveElements.allText(table).contains { $0.contains(secret) })
        // All three windows: main (controls), chat, movable.
        for id in ["delete-files", "chat-input", "movable-ping", "language-zh"] {
            #expect(listed.contains { $0.identifier == id }, "\(id) is listed")
        }
        // Actionable elements before plain text.
        if let firstText = listed.firstIndex(where: { $0.role == "AXStaticText" }),
            let lastControl = listed.lastIndex(where: { ElementWalk.actionable.contains($0.role) && $0.enabled })
        {
            #expect(lastControl < firstText)
        }
        let seconds = await LiveElements.time(worker, target)
        print(
            "MEASURE element read, FixtureApp controls: \(table.count) listed of \(read.visited) visited, median \(LiveElements.ms(LiveElements.median(seconds))) ms, max \(LiveElements.ms(seconds.max() ?? 0)) ms"
        )

        // The delete dialog opens as a sheet: listed first, with its text.
        let shown = fixture.lastSeq
        #expect(try await ax.press("delete-files") == .success)
        _ = try await fixture.waitFor("delete.dialogShown", after: shown)
        let (_, withSheet) = try await LiveElements.read(worker, target, seq: 2000) { t in
            t.ordered.first?.layer == .sheet
        }
        let sheetItems = withSheet.ordered.prefix { $0.layer == .sheet }
        let ok = try #require(sheetItems.first { $0.identifier == "delete-ok" })
        #expect(ok.dialog?.isEmpty == false)
        #expect(sheetItems.contains { $0.identifier == "delete-cancel" })
        #expect(try await ax.press("delete-cancel") == .success)
        _ = try await fixture.waitFor("delete.cancelled", after: shown)

        // Checked again before acting: an element still on screen is the same.
        let (_, after) = try await LiveElements.read(worker, target, seq: 3000) { t in
            t.ordered.first?.layer != .sheet && t.ordered.contains { $0.identifier == "delete-files" }
        }
        let button = try #require(after.ordered.first { $0.identifier == "delete-files" })
        guard case .same(let entry) = await worker.recheck(table: after.id, n: button.id) else {
            Issue.record("delete-files should still be the same element")
            return
        }
        #expect(entry.snapshot.pid == fixture.pid)

        // The app quits: the element is stale and the next read says why.
        fixture.terminate()
        guard case .stale = await worker.recheck(table: after.id, n: button.id) else {
            Issue.record("a closed app's element must be stale")
            return
        }
        guard case .unavailable(.targetGone) = await worker.read(
            ElementReadRequest(frameSeq: 4000, mapping: LiveElements.mapping, target: target)
        ).outcome else {
            Issue.record("expected target_gone")
            return
        }
    }

    /// FixtureApp's web page: its fields are read and marked as web content;
    /// the web password field (with a typed value) never.
    @Test(.enabled(if: LiveElements.ready("ElementReadEndToEndTests.fixtureAppWebPageIsReadWithoutItsPasswordField", fixture: true)))
    func fixtureAppWebPageIsReadWithoutItsPasswordField() async throws {
        let fixture = try await Self.launchFixture(section: "web")
        defer { fixture.terminate() }
        let ax = FixtureAX(pid: fixture.pid)
        let target = try #require(ProcessLookup.target(pid: fixture.pid))
        let field = try await ax.waitForElement("web-password", web: true, timeout: 10)
        let secret = LiveElements.marker()
        #expect(AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, secret as CFString) == .success)

        let worker = AXWorker()
        // The page builds its accessibility tree a moment after it loads.
        let deadline = Date().addingTimeInterval(10)
        var seq: UInt32 = 1
        var found: (read: ElementRead, table: ElementTable, inWeb: Int)?
        while found == nil, Date() < deadline {
            let read = await worker.read(ElementReadRequest(frameSeq: seq, mapping: LiveElements.mapping, target: target))
            seq += 1
            if let table = read.table {
                var inWeb = 0
                for e in table.ordered where await worker.entry(table: table.id, n: e.id)?.ref.traits.inWebArea == true {
                    inWeb += 1
                }
                if inWeb > 0 { found = (read, table, inWeb) }
            }
            if found == nil { try await Task.sleep(for: .milliseconds(200)) }
        }
        let (read, table, inWeb) = try #require(found, "no element of the web page was listed")
        #expect(!table.ordered.contains(where: LiveElements.isSecure))
        #expect(!LiveElements.allText(table).contains { $0.contains(secret) })
        print("MEASURE element read, FixtureApp web page: \(table.count) listed (\(inWeb) in the page) of \(read.visited) visited, \(LiveElements.ms(read.seconds)) ms")
    }

    /// More than 150 elements, a sheet open, the window behind others: the
    /// table lists the sheet first, then 148 enabled controls; the password
    /// field appears nowhere; the time of a 150-element read is printed.
    @Test(.enabled(if: LiveElements.ready("ElementReadEndToEndTests.aProbeWindowGives150ElementsWithTheSheetFirst")))
    func aProbeWindowGives150ElementsWithTheSheetFirst() async throws {
        let secret = LiveElements.marker()
        let app = try ProbeWindow.launch(secret: secret, sheet: true)
        defer { app.terminate() }
        try await app.waitForWindow()
        let worker = AXWorker()

        let (read, table) = try await LiveElements.read(worker, app.target) { t in
            t.count == 150 && t.ordered.contains { $0.layer == .sheet }
        }
        #expect(table.truncated)
        let listed = table.ordered
        #expect(listed.map(\.id) == Array(1...150))
        #expect(!listed.contains { $0.identifier == "probe-secret" })
        #expect(!listed.contains(where: LiveElements.isSecure))
        #expect(!LiveElements.allText(table).contains { $0.contains(secret) })

        let sheetItems = listed.prefix { $0.layer == .sheet }
        let delete = try #require(sheetItems.first { $0.title == "Delete" })
        #expect(delete.dialog?.contains("Delete probe item?") == true)
        #expect(delete.dialog?.contains("This cannot be undone.") == true)
        let rest = listed.dropFirst(sheetItems.count)
        #expect(rest.contains { $0.identifier == "probe-name" && $0.value == "Jev" })
        #expect(rest.contains { $0.identifier == "probe-search" && $0.role == "AXSearchField" })
        #expect(!rest.contains { $0.role == "AXStaticText" })

        // Same window, same elements: the table keeps its id for the next frame.
        let again = await worker.read(ElementReadRequest(frameSeq: 1000, mapping: LiveElements.mapping, target: app.target))
        if case .table(let t, let unchanged) = again.outcome {
            #expect(unchanged && t.id == table.id && t.frameSeq == 1000)
        } else {
            Issue.record("second read failed: \(again.outcome)")
        }

        let seconds = await LiveElements.time(worker, app.target, firstSeq: 2000)
        print(
            "MEASURE element read, probe window, 150 listed of \(read.visited) visited: median \(LiveElements.ms(LiveElements.median(seconds))) ms, max \(LiveElements.ms(seconds.max() ?? 0)) ms"
        )
        #expect(LiveElements.median(seconds) < 1.5)
    }
}
