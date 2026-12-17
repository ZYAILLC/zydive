import AppCore
import ApplicationServices
import Foundation
import LegacyCapture
import MacBridge
import TestSupport

/// Helpers for the live element tests. Every live test starts its own app
/// process (FixtureApp, a probe window compiled from the source below, or a
/// browser with an empty profile), reads only that process, and ends it.
/// They put windows on screen, so they run only with `ZY_LIVE_TESTS=1`.
enum LiveElements {
    /// True when the live test `test` may run; otherwise prints why it is skipped.
    /// `fixture`: the test also needs a built FixtureApp (`scripts/e2e.sh`).
    static func ready(_ test: String, fixture: Bool = false) -> Bool {
        // Checked first, so nothing below (in particular FixtureApp's probe
        // launch) ever runs while live tests are off.
        guard LiveTests.ready(test) else { return false }
        guard AXIsProcessTrusted() else {
            printSkipped(test, reason: "this process has no Accessibility permission")
            return false
        }
        if fixture, let reason = FixtureAppSession.unavailableReason {
            printSkipped(test, reason: reason)
            return false
        }
        return true
    }

    /// The display the test windows open on, as a frame mapping.
    static var mapping: Mapping { Displays.mapping(for: Displays.main) }

    /// Reads `target` until `accept` likes the table (apps fill their tree a
    /// moment after the window shows), or fails after `timeout` seconds.
    static func read(
        _ worker: AXWorker, _ target: TargetProcess, seq: UInt32 = 1, timeout: Double = 10,
        until accept: (ElementTable) -> Bool = { _ in true }
    ) async throws -> (ElementRead, ElementTable) {
        let deadline = Date().addingTimeInterval(timeout)
        var s = seq
        while true {
            let read = await worker.read(ElementReadRequest(frameSeq: s, mapping: mapping, target: target))
            if let table = read.table, accept(table) { return (read, table) }
            guard Date() < deadline else { throw LiveElementError.noTable("\(read.outcome)") }
            s += 1
            try await Task.sleep(for: .milliseconds(200))
        }
    }

    /// `count` fresh reads; returns their times in seconds.
    static func time(_ worker: AXWorker, _ target: TargetProcess, count: Int = 10, firstSeq: UInt32 = 1000) async -> [Double] {
        var seconds: [Double] = []
        for i in 0..<count {
            let r = await worker.read(ElementReadRequest(frameSeq: firstSeq + UInt32(i), mapping: mapping, target: target))
            seconds.append(r.seconds)
        }
        return seconds
    }

    /// Every text a table shows, for "the secret appears nowhere" checks.
    static func allText(_ table: ElementTable) -> [String] {
        table.ordered.flatMap { e in
            [e.title, e.label, e.placeholder, e.help, e.identifier, e.value, e.ancestor, e.dialog].compactMap { $0 }
        }
    }

    static func isSecure(_ e: UIElementInfo) -> Bool {
        e.role.contains("Secure") || (e.subrole ?? "").contains("Secure")
    }

    static func median(_ xs: [Double]) -> Double {
        let s = xs.sorted()
        return s.isEmpty ? 0 : s[s.count / 2]
    }

    static func ms(_ seconds: Double) -> String { String(format: "%.1f", seconds * 1000) }

    /// A random marker that stands in for a typed password. Not a real secret.
    static func marker() -> String { "probe-\(UUID().uuidString.prefix(12))" }

    static func tempDir(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "\(name)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

enum LiveElementError: Error {
    case notStarted, noWindow, compileFailed(String), noTable(String)
}

/// A process a live test started and ends: never any other.
final class LiveProcess: @unchecked Sendable {
    // @unchecked: `process` is only used to signal and poll, which it allows from any thread.
    let process: Process
    let target: TargetProcess
    private let cleanup: [URL]

    init(executable: URL, arguments: [String] = [], environment: [String: String] = [:], cleanup: [URL] = []) throws {
        let p = Process()
        p.executableURL = executable
        p.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        env.merge(environment) { _, new in new }
        p.environment = env
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        process = p
        self.cleanup = cleanup
        guard let t = ProcessLookup.target(pid: p.processIdentifier) else {
            p.terminate()
            throw LiveElementError.notStarted
        }
        target = t
    }

    var pid: pid_t { target.pid }

    /// SIGTERM, up to 3 seconds to quit, then SIGKILL; then removes its files.
    func terminate() {
        if process.isRunning {
            process.terminate()
            let deadline = Date().addingTimeInterval(3)
            while process.isRunning, Date() < deadline { usleep(20_000) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        for url in cleanup { try? FileManager.default.removeItem(at: url) }
    }

    deinit { terminate() }

    /// Waits (real time, polling) until the app shows a window.
    func waitForWindow(timeout: Double = 15) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while AXNode.application(pid: pid).windows.isEmpty {
            guard Date() < deadline, process.isRunning else { throw LiveElementError.noWindow }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}

/// A window with 12 labels, a text field, a password field holding a
/// marker, a search field, a disabled button and `PROBE_BUTTONS` buttons:
/// more than 150 elements, which FixtureApp does not show at once. It is
/// ordered behind other windows and never activated, like a target app in
/// the background; with `PROBE_SHEET=1` a sheet is open on it.
enum ProbeWindow {
    static let source = #"""
        import AppKit

        let env = ProcessInfo.processInfo.environment
        let secret = env["PROBE_SECRET"] ?? ""
        let count = Int(env["PROBE_BUTTONS"] ?? "180") ?? 180

        final class Delegate: NSObject, NSApplicationDelegate {
            var window: NSWindow!
            func applicationDidFinishLaunching(_ n: Notification) {
                let screen = NSScreen.screens[0].visibleFrame
                let size = NSSize(width: 960, height: 560)
                window = NSWindow(
                    contentRect: NSRect(x: screen.minX + 20, y: screen.minY + 20, width: size.width, height: size.height),
                    styleMask: [.titled], backing: .buffered, defer: false)
                window.title = "Element probe"
                let content = NSView(frame: NSRect(origin: .zero, size: size))
                var y = size.height - 40
                for i in 0..<12 {
                    let label = NSTextField(labelWithString: "Note \(i + 1)")
                    label.frame = NSRect(x: 10 + CGFloat(i) * 78, y: y, width: 74, height: 18)
                    content.addSubview(label)
                }
                y -= 34
                let name = NSTextField(frame: NSRect(x: 10, y: y, width: 220, height: 24))
                name.placeholderString = "Name"
                name.stringValue = "Jev"
                name.setAccessibilityIdentifier("probe-name")
                let secure = NSSecureTextField(frame: NSRect(x: 240, y: y, width: 220, height: 24))
                secure.placeholderString = "Password"
                secure.stringValue = secret
                secure.setAccessibilityIdentifier("probe-secret")
                let search = NSSearchField(frame: NSRect(x: 470, y: y, width: 220, height: 24))
                search.setAccessibilityIdentifier("probe-search")
                let disabled = NSButton(title: "Disabled action", target: nil, action: nil)
                disabled.isEnabled = false
                disabled.frame = NSRect(x: 700, y: y, width: 160, height: 24)
                for v in [name, secure, search, disabled] as [NSView] { content.addSubview(v) }
                y -= 34
                for i in 0..<count {
                    let b = NSButton(title: "Item \(i + 1)", target: nil, action: nil)
                    b.controlSize = .small
                    b.frame = NSRect(x: 10 + CGFloat(i % 12) * 78, y: y - CGFloat(i / 12) * 26, width: 74, height: 24)
                    content.addSubview(b)
                }
                window.contentView = content
                window.orderBack(nil)
                if env["PROBE_SHEET"] == "1" {
                    let alert = NSAlert()
                    alert.messageText = "Delete probe item?"
                    alert.informativeText = "This cannot be undone."
                    alert.addButton(withTitle: "Delete")
                    alert.addButton(withTitle: "Cancel")
                    alert.beginSheetModal(for: window)
                }
            }
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = Delegate()
        app.delegate = delegate
        app.run()
        """#

    /// Compiles the probe once per source version into the temporary folder.
    static func executable() throws -> URL {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in source.utf8 { hash = (hash ^ UInt64(b)) &* 0x100_0000_01b3 }
        let dir = FileManager.default.temporaryDirectory.appending(path: "element-probe-\(String(hash, radix: 16))")
        let exe = dir.appending(path: "probe")
        if FileManager.default.isExecutableFile(atPath: exe.path) { return exe }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let src = dir.appending(path: "main.swift")
        try source.write(to: src, atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = URL(filePath: "/usr/bin/xcrun")
        p.arguments = ["--sdk", "macosx", "swiftc", "-swift-version", "5", "-o", exe.path, src.path]
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        let out = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw LiveElementError.compileFailed(String(decoding: out, as: UTF8.self)) }
        return exe
    }

    static func launch(secret: String, sheet: Bool, buttons: Int = 180) throws -> LiveProcess {
        try LiveProcess(
            executable: executable(),
            environment: ["PROBE_SECRET": secret, "PROBE_SHEET": sheet ? "1" : "0", "PROBE_BUTTONS": "\(buttons)"])
    }
}
