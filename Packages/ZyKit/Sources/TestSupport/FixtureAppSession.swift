import AppKit
import ApplicationServices
import Foundation

/// Launches FixtureApp for an end-to-end test and reads its action log.
///
/// The app comes from the `ZY_FIXTURE_APP` environment variable (path to
/// `FixtureApp.app`), which `scripts/e2e.sh` sets after building it. Each
/// session starts its own FixtureApp process with its own log file and
/// terminates exactly that process; it never touches other running apps.
public final class FixtureAppSession: @unchecked Sendable {
    // @unchecked: all stored properties are immutable after init; `Process`
    // is only used to terminate and wait, which it allows from any thread.

    public enum Failure: Error, CustomStringConvertible {
        case notReady(String)
        case timedOut(String)
        public var description: String {
            switch self {
            case .notReady(let s): "FixtureApp did not start: \(s)"
            case .timedOut(let s): "timed out waiting for \(s)"
            }
        }
    }

    /// The FixtureApp bundle to test, from `ZY_FIXTURE_APP`.
    public static var appURL: URL? {
        guard let path = ProcessInfo.processInfo.environment["ZY_FIXTURE_APP"], !path.isEmpty else { return nil }
        return URL(filePath: path, directoryHint: .isDirectory)
    }

    /// Why end-to-end tests cannot run in this process, or nil when they
    /// can. Checked once per test process: the app must exist, this process
    /// needs Accessibility permission, and the app's (floating) windows must
    /// reach the screen without activating it, which a short probe launch
    /// checks (they do not while the display sleeps, for example).
    public static let unavailableReason: String? = {
        if let off = LiveTests.offReason { return off }
        guard let app = appURL else { return "ZY_FIXTURE_APP is not set (run scripts/e2e.sh)" }
        guard FileManager.default.isExecutableFile(atPath: executable(in: app).path) else {
            return "no FixtureApp at \(app.path)"
        }
        guard AXIsProcessTrusted() else { return "this process has no Accessibility permission" }
        guard windowsReachScreen(app: app) else {
            return "FixtureApp's windows do not reach the screen without activating it (is the screen locked or the display asleep?)"
        }
        return nil
    }()

    /// Starts FixtureApp for a moment and reports whether accessibility
    /// sees its windows. Blocks for at most `timeout` seconds plus shutdown.
    public static func windowsReachScreen(app: URL, timeout: Double = 8) -> Bool {
        let folder = FileManager.default.temporaryDirectory.appending(
            path: "fixture-probe-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let process = Process()
        process.executableURL = executable(in: app)
        var env = ProcessInfo.processInfo.environment
        env["ZY_FIXTURE_LOG"] = folder.appending(path: "actions.jsonl").path
        env["ZY_FIXTURE_FLOATING"] = "1"
        process.environment = env
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        defer { stop(process) }
        let ax = FixtureAX(pid: process.processIdentifier)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, process.isRunning {
            if !ax.windows.isEmpty { return true }
            usleep(100_000)
        }
        return false
    }

    public let process: Process
    public let logURL: URL
    public var pid: pid_t { process.processIdentifier }
    private let directory: URL

    /// Starts FixtureApp in `language` (`en` or `zh-Hans`) showing `section`
    /// and waits until it logged `app.ready` and its windows are on screen.
    ///
    /// With `floating` (the default) the windows stay above normal windows,
    /// so they are on screen, and reachable through accessibility, even
    /// while another app is in full screen; the app is still not activated.
    /// Tests that depend on normal window order pass false.
    public init(
        app: URL, language: String = "en", section: String? = nil, floating: Bool = true,
        environment: [String: String] = [:], timeout: Double = 15
    ) async throws {
        directory = FileManager.default.temporaryDirectory.appending(
            path: "fixture-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        logURL = directory.appending(path: "actions.jsonl")
        process = Process()
        process.executableURL = Self.executable(in: app)
        var env = ProcessInfo.processInfo.environment
        env["ZY_FIXTURE_LOG"] = logURL.path
        env["ZY_FIXTURE_LANG"] = language
        if let section { env["ZY_FIXTURE_SECTION"] = section }
        if floating { env["ZY_FIXTURE_FLOATING"] = "1" }
        env.merge(environment) { _, new in new }
        process.environment = env
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        do {
            _ = try await waitFor("app.ready", timeout: timeout)
            // Accessibility sees the windows only once they are on screen.
            let ax = FixtureAX(pid: process.processIdentifier)
            let deadline = Date().addingTimeInterval(5)
            while ax.windows.isEmpty {
                guard Date() < deadline else { throw Failure.timedOut("FixtureApp's windows to reach the screen") }
                try await Task.sleep(for: .milliseconds(50))
            }
        } catch {
            terminate()
            throw Failure.notReady("\(error)")
        }
    }

    deinit { terminate() }

    /// Ends the app and removes its log folder. Never blocks for long:
    /// SIGTERM, up to 3 seconds to quit, then SIGKILL. (`waitUntilExit` is
    /// not used: it can wait forever when called from the main thread.)
    public func terminate() {
        Self.stop(process)
        try? FileManager.default.removeItem(at: directory)
    }

    private static func stop(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        let deadline = Date().addingTimeInterval(3)
        while process.isRunning, Date() < deadline { usleep(20_000) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }

    /// Every log entry so far.
    public func entries() -> [FixtureLogEntry] { FixtureLogEntry.read(logURL) }

    /// Entries of one kind so far.
    public func entries(_ kind: String) -> [FixtureLogEntry] { entries().filter { $0.kind == kind } }

    /// Waits for the first entry of `kind` after sequence number `after`
    /// that satisfies `match`. Polls the log every 50 ms of real time.
    public func waitFor(
        _ kind: String, after: Int = 0, timeout: Double = 5,
        where match: @Sendable (FixtureLogEntry) -> Bool = { _ in true }
    ) async throws -> FixtureLogEntry {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if let entry = entries().first(where: { $0.seq > after && $0.kind == kind && match($0) }) { return entry }
            guard Date() < deadline, process.isRunning else { throw Failure.timedOut("log entry \(kind)") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Sequence number of the newest entry, for `waitFor(_:after:)`.
    public var lastSeq: Int { entries().last?.seq ?? 0 }

    private static func executable(in app: URL) -> URL { app.appending(path: "Contents/MacOS/FixtureApp") }
}

/// Minimal accessibility access for end-to-end tests: find FixtureApp's
/// controls by accessibility identifier and press or fill them. Only ever
/// used on a FixtureApp process the test started.
public struct FixtureAX: @unchecked Sendable {
    // @unchecked: AXUIElement is an immutable CF reference that the
    // accessibility API allows from any thread.

    public let app: AXUIElement

    public init(pid: pid_t) {
        app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 2)
    }

    /// The app's windows. Searches start here, not at the application
    /// element, so the menu bar (which includes system menus) is never read.
    /// Only real windows count: while the screen is locked, accessibility
    /// lists the application itself in place of each window.
    public var windows: [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
            let list = value as? [AXUIElement]
        else { return [] }
        return list.filter { string($0, kAXRoleAttribute) == (kAXWindowRole as String) }
    }

    /// The first element (breadth-first, all windows) whose AXIdentifier is `identifier`.
    public func element(_ identifier: String, maxNodes: Int = 5000) -> AXUIElement? {
        var queue: [AXUIElement] = windows
        var seen = 0
        while !queue.isEmpty, seen < maxNodes {
            let node = queue.removeFirst()
            seen += 1
            if string(node, kAXIdentifierAttribute) == identifier { return node }
            queue.append(contentsOf: children(node))
        }
        return nil
    }

    /// The first element of the embedded web page whose HTML id is `id`.
    public func webElement(_ id: String, maxNodes: Int = 5000) -> AXUIElement? {
        var queue: [AXUIElement] = windows
        var seen = 0
        while !queue.isEmpty, seen < maxNodes {
            let node = queue.removeFirst()
            seen += 1
            if string(node, "AXDOMIdentifier") == id { return node }
            queue.append(contentsOf: children(node))
        }
        return nil
    }

    /// Waits until an element with `identifier` (or, with `web`, an HTML
    /// element with that id) exists (real time).
    public func waitForElement(_ identifier: String, web: Bool = false, timeout: Double = 5) async throws -> AXUIElement {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if let e = web ? webElement(identifier) : element(identifier) { return e }
            guard Date() < deadline else { throw FixtureAppSession.Failure.timedOut("element \(identifier)") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    public func children(_ element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
            let list = value as? [AXUIElement]
        else { return [] }
        return list
    }

    public func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    /// AXPress on the element with `identifier`.
    public func press(_ identifier: String) async throws -> AXError {
        let e = try await waitForElement(identifier)
        return AXUIElementPerformAction(e, kAXPressAction as CFString)
    }

    /// Sets AXValue of the element with `identifier`.
    public func setValue(_ identifier: String, _ text: String) async throws -> AXError {
        let e = try await waitForElement(identifier)
        return AXUIElementSetAttributeValue(e, kAXValueAttribute as CFString, text as CFString)
    }

    /// AXTitle (or AXValue for text) of the element with `identifier`.
    public func title(_ identifier: String) async throws -> String? {
        let e = try await waitForElement(identifier)
        return string(e, kAXTitleAttribute) ?? string(e, kAXValueAttribute)
    }
}
