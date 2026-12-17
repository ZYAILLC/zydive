import AppCore
import ApplicationServices
import Foundation
import MacBridge
import TestSupport
import Testing

/// Chrome and Electron, only when asked for, on top of `ZY_LIVE_TESTS=1`:
/// each test starts its own instance with a new, empty profile in a
/// temporary folder and a local test page, reads only that process, and
/// quits it. The user's own browser windows, tabs and profile are never
/// opened or read. (Safari cannot be started as a separate instance, so it
/// is not tested here.)
///
///   ZY_AX_BROWSER_TESTS=1              run the Chrome test
///   ZY_AX_CHROME=<path>                Chrome executable (default: /Applications/Google Chrome.app)
///   ZY_AX_ELECTRON_APP=<Electron.app>  run the Electron test with this runtime
///
/// The tests print the address bar's role and names ("BROWSER ..." lines),
/// which the address-bar safety rule matches.
@Suite(.serialized, .liveExclusive) struct BrowserElementEndToEndTests {
    static let env = ProcessInfo.processInfo.environment

    static var chromePath: String {
        env["ZY_AX_CHROME"] ?? "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    }

    static func chromeReady(_ test: String) -> Bool {
        guard LiveElements.ready(test) else { return false }
        guard env["ZY_AX_BROWSER_TESTS"] == "1" else {
            printSkipped(test, reason: "set ZY_AX_BROWSER_TESTS=1 to start a separate Chrome with an empty profile")
            return false
        }
        guard FileManager.default.isExecutableFile(atPath: chromePath) else {
            printSkipped(test, reason: "Chrome not found at \(chromePath)")
            return false
        }
        return true
    }

    static func electronReady(_ test: String) -> Bool {
        guard LiveElements.ready(test) else { return false }
        guard let app = env["ZY_AX_ELECTRON_APP"] else {
            printSkipped(test, reason: "set ZY_AX_ELECTRON_APP to an Electron.app runtime to run it on a local test page")
            return false
        }
        guard FileManager.default.isExecutableFile(atPath: app + "/Contents/MacOS/Electron") else {
            printSkipped(test, reason: "no Electron executable in \(app)")
            return false
        }
        return true
    }

    /// A local page with a text field, a password field holding `secret`, a button and a link.
    static func page(secret: String, in dir: URL) throws -> URL {
        let html = """
            <!doctype html><html><head><meta charset="utf-8"><title>Element probe page</title></head><body>
            <h1>Element probe page</h1>
            <label>User <input id="user" value="jev"></label>
            <label>Password <input id="pw" type="password"></label>
            <button id="go">Search catalog</button>
            <a href="#more">More results</a>
            <script>document.getElementById('pw').value = '\(secret)';</script>
            </body></html>
            """
        let url = dir.appending(path: "index.html")
        try html.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// A tab of the test's own Chrome window, by title.
    static func tab(titled title: String, in app: LiveProcess) -> AXNode? {
        var queue = AXNode.application(pid: app.pid).windows
        var seen = 0
        while !queue.isEmpty, seen < 3000 {
            let n = queue.removeFirst()
            seen += 1
            if n.subrole == "AXTabButton", n.title == title { return n }
            queue.append(contentsOf: n.children)
        }
        return nil
    }

    static func describe(_ e: UIElementInfo) -> String {
        "role=\(e.role) subrole=\(e.subrole ?? "-") title=\(e.title ?? "-") label=\(e.label ?? "-") "
            + "placeholder=\(e.placeholder ?? "-") identifier=\(e.identifier ?? "-")"
    }

    static func manualFlag(_ app: LiveProcess) -> Bool? {
        let (err, value) = AXNode.application(pid: app.pid).read(ManualAccessibilityLedger.attribute)
        return err == .success ? value as? Bool : nil
    }

    static func hasPageButton(_ t: ElementTable) -> Bool {
        t.ordered.contains { ($0.title ?? $0.label ?? $0.value ?? "").contains("Search catalog") }
    }

    @Test(
        .enabled(if: chromeReady("BrowserElementEndToEndTests.chromePageIsReadWithoutPasswordAndShowsTheAddressBar")),
        arguments: ["en", "zh-Hans"])
    func chromePageIsReadWithoutPasswordAndShowsTheAddressBar(language: String) async throws {
        let dir = try LiveElements.tempDir("chrome-probe")
        let secret = LiveElements.marker()
        let page = try Self.page(secret: secret, in: dir)
        let app = try LiveProcess(
            executable: URL(filePath: Self.chromePath),
            arguments: [
                "--user-data-dir=\(dir.appending(path: "profile").path)", "--no-first-run", "--no-default-browser-check",
                "--use-mock-keychain", "--disable-sync", "--disable-extensions", "--window-position=60,60",
                "--window-size=1000,700", "--lang=\(language == "en" ? "en-US" : "zh-CN")", "--new-window",
                page.absoluteString,
            ],
            cleanup: [dir])
        defer { app.terminate() }
        try await app.waitForWindow(timeout: 20)
        let deadline = Date().addingTimeInterval(20)
        var tab = Self.tab(titled: "Element probe page", in: app)
        while tab == nil, Date() < deadline {
            try await Task.sleep(for: .milliseconds(250))
            tab = Self.tab(titled: "Element probe page", in: app)
        }
        let pageTab = try #require(tab)
        #expect(pageTab.perform(kAXPressAction) == .success)
        let worker = AXWorker()
        let (_, table) = try await LiveElements.read(worker, app.target, timeout: 20, until: Self.hasPageButton)
        #expect(!table.ordered.contains(where: LiveElements.isSecure))
        #expect(!LiveElements.allText(table).contains { $0.contains(secret) })
        #expect(table.ordered.contains { $0.value == "jev" })
        let flag = Self.manualFlag(app)
        let flipped = await worker.manualAccessibilityFlipped.contains(app.target)

        var toolbarFields: [UIElementInfo] = []
        var webCount = 0
        for e in table.ordered {
            guard let traits = await worker.entry(table: table.id, n: e.id)?.ref.traits else { continue }
            if traits.inWebArea { webCount += 1 }
            if traits.inToolbar && !traits.inWebArea && ElementWalk.textRoles.contains(e.role) { toolbarFields.append(e) }
        }
        #expect(webCount > 0)
        #expect(!toolbarFields.isEmpty)
        for f in toolbarFields { print("BROWSER chrome \(language) address bar: \(Self.describe(f))") }
        await worker.restoreManualAccessibility()
        #expect(await worker.manualAccessibilityFlipped.isEmpty)
        // Set back only when the reader was the one that turned it on.
        if flipped { #expect(Self.manualFlag(app) == false) }
        print("BROWSER chrome \(language) AXManualAccessibility: \(flag.map { "\($0)" } ?? "unsupported"), turned on by the reader: \(flipped)")
    }

    @Test(.enabled(if: electronReady("BrowserElementEndToEndTests.electronPageIsReadWithoutPassword")))
    func electronPageIsReadWithoutPassword() async throws {
        let runtime = try #require(Self.env["ZY_AX_ELECTRON_APP"])
        let dir = try LiveElements.tempDir("electron-probe")
        let secret = LiveElements.marker()
        _ = try Self.page(secret: secret, in: dir)
        try #"{"name":"element-probe","main":"main.js"}"#.write(
            to: dir.appending(path: "package.json"), atomically: true, encoding: .utf8)
        try """
            const { app, BrowserWindow } = require('electron');
            app.whenReady().then(() => {
              const w = new BrowserWindow({ x: 80, y: 80, width: 900, height: 600 });
              w.loadFile(require('path').join(__dirname, 'index.html'));
            });
            app.on('window-all-closed', () => app.quit());
            """.write(to: dir.appending(path: "main.js"), atomically: true, encoding: .utf8)
        let app = try LiveProcess(
            executable: URL(filePath: runtime + "/Contents/MacOS/Electron"),
            arguments: [dir.path, "--user-data-dir=\(dir.appending(path: "profile").path)", "--use-mock-keychain"],
            cleanup: [dir])
        defer { app.terminate() }
        try await app.waitForWindow(timeout: 20)
        let worker = AXWorker()
        let (read, table) = try await LiveElements.read(worker, app.target, timeout: 20, until: Self.hasPageButton)
        #expect(!table.ordered.contains(where: LiveElements.isSecure))
        #expect(!LiveElements.allText(table).contains { $0.contains(secret) })
        #expect(table.ordered.contains { $0.value == "jev" })
        let flipped = await worker.manualAccessibilityFlipped.contains(app.target)
        print("BROWSER electron AXManualAccessibility turned on by the reader: \(flipped)")
        print("MEASURE element read, Electron test page: \(table.count) listed of \(read.visited) visited, \(LiveElements.ms(read.seconds)) ms")
        await worker.restoreManualAccessibility()
        if flipped { #expect(Self.manualFlag(app) == false) }
    }
}
