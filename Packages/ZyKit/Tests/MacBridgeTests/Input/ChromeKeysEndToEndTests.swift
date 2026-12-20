import AppKit
import ApplicationServices
import Foundation
import TestSupport
import Testing

@testable import AppCore
@testable import MacBridge

/// Typing and Return in a real Chrome, in background mode: the address bar
/// and a form on a page. Runs only with `ZY_LIVE_TESTS=1` and
/// `ZY_AX_BROWSER_TESTS=1`, in its own Chrome with a new, empty profile and
/// local pages; the user's own browser is never opened or read.
@Suite(.serialized, .liveExclusive) struct ChromeKeysEndToEndTests {
    static func ready(_ test: String) -> Bool {
        BrowserElementEndToEndTests.chromeReady(test) && AXIsProcessTrusted() && CGPreflightPostEventAccess()
    }

    struct Pages {
        let dir: URL
        let first: URL
        let second: URL
    }

    static func pages() throws -> Pages {
        let dir = try LiveElements.tempDir("chrome-keys")
        let first = dir.appending(path: "first.html")
        let second = dir.appending(path: "second.html")
        try """
            <!doctype html><html><head><meta charset="utf-8"><title>Keys first page</title></head><body>
            <form action="second.html"><label>Query <input id="q" name="q" autofocus></label>
            <button>Search catalog</button></form>
            </body></html>
            """.write(to: first, atomically: true, encoding: .utf8)
        try """
            <!doctype html><html><head><meta charset="utf-8"><title>Keys second page</title></head><body>
            <h1>Arrived</h1><script>document.title = 'Keys second page ' + decodeURIComponent(location.search.replace(/\\+/g, ' '));</script></body></html>
            """.write(to: second, atomically: true, encoding: .utf8)
        return Pages(dir: dir, first: first, second: second)
    }

    static func chrome(_ pages: Pages) throws -> LiveProcess {
        try LiveProcess(
            executable: URL(filePath: BrowserElementEndToEndTests.chromePath),
            arguments: [
                "--user-data-dir=\(pages.dir.appending(path: "profile").path)", "--no-first-run",
                "--no-default-browser-check", "--use-mock-keychain", "--disable-sync", "--disable-extensions",
                "--window-position=60,60", "--window-size=1000,700", "--lang=en-US", "--new-window",
                pages.first.absoluteString,
            ],
            cleanup: [pages.dir])
    }

    static func find(in app: LiveProcess, limit: Int = 4000, _ match: (AXNode) -> Bool) -> AXNode? {
        var queue = AXNode.application(pid: app.pid).windows
        var seen = 0
        while !queue.isEmpty, seen < limit {
            let n = queue.removeFirst()
            seen += 1
            if match(n) { return n }
            queue.append(contentsOf: n.children)
        }
        return nil
    }

    static func waitTab(_ title: String, in app: LiveProcess, timeout: Double) async throws -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if find(in: app, { $0.subrole == "AXTabButton" && $0.title.hasPrefix(title) }) != nil { return true }
            try await Task.sleep(for: .milliseconds(200))
        }
        return false
    }

    /// The toolbar's address field: a text field outside the page.
    static func addressBar(in app: LiveProcess) -> AXNode? {
        find(in: app) { $0.role == kAXTextFieldRole && ($0.value ?? "").contains("first.html") }
            ?? find(in: app) { $0.role == kAXTextFieldRole && $0.parent?.role == kAXToolbarRole }
    }

    func backend(accessibility: Bool = true) -> MacInputBackend {
        let stop = InputStopSignal()
        return MacInputBackend(
            environment: InputEnvironment(
                clock: SystemSessionClock(), stop: stop, poster: CGEventPoster(stop: stop), useAccessibility: accessibility))
    }

    func run(_ backend: MacInputBackend, _ command: Command, _ app: LiveProcess) async -> ActionResult {
        let (line, permit) = InputTesting.permitted(command, target: app.target)
        let frame = InputTesting.frame(LiveElements.mapping)
        return await backend.perform(
            line, permit: permit, target: app.target, frame: frame, table: nil, mode: .background, axOnly: false)
    }

    static func describe(_ r: ActionResult) -> String {
        "ok=\(r.ok) via=\(r.via) code=\(r.code.map { "\($0)" } ?? "-") detail=\(r.detail ?? "-")"
    }

    /// Puts another app in front when `behind`, so Chrome is not active.
    @MainActor static func arrange(_ app: LiveProcess, behind: Bool) async throws {
        let chrome = NSRunningApplication(processIdentifier: app.pid)
        if behind {
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.activate()
        } else {
            chrome?.activate()
        }
        try await Task.sleep(for: .milliseconds(800))
        print("CHROMEKEYS chrome active: \(chrome?.isActive ?? false) (wanted behind: \(behind))")
    }

    @Test(.enabled(if: ready("ChromeKeysEndToEndTests.addressBarReturnLoadsThePage")), arguments: [false, true])
    func addressBarReturnLoadsThePage(behind: Bool) async throws {
        let pages = try Self.pages()
        let app = try Self.chrome(pages)
        defer { app.terminate() }
        try await app.waitForWindow(timeout: 20)
        #expect(try await Self.waitTab("Keys first page", in: app, timeout: 20))
        try await Self.arrange(app, behind: behind)
        let bar = try #require(Self.addressBar(in: app))
        print("CHROMEKEYS address bar actions: \(AXHandle(bar.element).actions) value=\(bar.value ?? "-")")
        #expect(bar.set(kAXFocusedAttribute, kCFBooleanTrue) == .success)
        try await Task.sleep(for: .milliseconds(300))
        let backend = backend()
        let all = await run(backend, .press(keys: ["cmd", "a"]), app)
        print("CHROMEKEYS behind=\(behind) select all: \(Self.describe(all))")
        let typed = await run(backend, .type(pages.second.absoluteString), app)
        print("CHROMEKEYS behind=\(behind) type: \(Self.describe(typed)) value=\(bar.value ?? "-")")
        let pressed = await run(backend, .press(keys: ["return"]), app)
        print("CHROMEKEYS behind=\(behind) return: \(Self.describe(pressed))")
        #expect(all.ok && typed.ok && typed.via == .events)
        let arrived = try await Self.waitTab("Keys second page", in: app, timeout: 5)
        print("CHROMEKEYS behind=\(behind) address bar arrived: \(arrived)")
        #expect(pressed.ok)
        #expect(arrived)
    }

    @Test(.enabled(if: ready("ChromeKeysEndToEndTests.formReturnSubmits")), arguments: [false, true])
    func formReturnSubmits(behind: Bool) async throws {
        let pages = try Self.pages()
        let app = try Self.chrome(pages)
        defer { app.terminate() }
        try await app.waitForWindow(timeout: 20)
        #expect(try await Self.waitTab("Keys first page", in: app, timeout: 20))
        let worker = AXWorker()
        _ = try await LiveElements.read(worker, app.target, timeout: 20, until: BrowserElementEndToEndTests.hasPageButton)
        try await Self.arrange(app, behind: behind)
        let field = Self.find(in: app) { $0.role == kAXTextFieldRole && $0.parent?.role != kAXToolbarRole && ($0.value ?? "") == "" }
        if let field {
            print("CHROMEKEYS page field actions: \(AXHandle(field.element).actions) focus: \(field.set(kAXFocusedAttribute, kCFBooleanTrue).rawValue)")
        } else {
            print("CHROMEKEYS page field not found through accessibility")
        }
        try await Task.sleep(for: .milliseconds(300))
        let backend = backend()
        let typed = await run(backend, .type("plain words"), app)
        print("CHROMEKEYS behind=\(behind) form type: \(Self.describe(typed)) value=\(field?.value ?? "-")")
        let pressed = await run(backend, .press(keys: ["return"]), app)
        print("CHROMEKEYS behind=\(behind) form return: \(Self.describe(pressed))")
        #expect(typed.ok)
        let arrived = try await Self.waitTab("Keys second page ?q=plain words", in: app, timeout: 5)
        print("CHROMEKEYS behind=\(behind) form arrived: \(arrived)")
        await worker.restoreManualAccessibility()
        #expect(pressed.ok)
        #expect(arrived)
    }
}
