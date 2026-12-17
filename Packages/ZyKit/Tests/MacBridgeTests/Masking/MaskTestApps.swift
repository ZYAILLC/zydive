import AppCore
import AppKit
import ApplicationServices
import Foundation
import MacBridge
import TestSupport
import Testing

/// Small test apps that the masking tests open, capture and inspect instead
/// of anything the user has open. One program, three app bundles with their
/// own bundle ids:
///
/// - `fields`: a window with a native password field (focused) and a web
///   page with a password input, both filled, on a bright background;
/// - `vault`: stands in for a password manager (its bundle id goes on the
///   never-look list in the tests); a magenta window with a password field;
/// - `cover`: a plain cyan window to put in front of the others.
///
/// Built once per source change into `build/test-apps/` with swiftc. Nothing
/// is captured except these apps' own windows, and frames stay in memory.
/// They put windows on screen, so only live tests (`ZY_LIVE_TESTS=1`) use them.
enum MaskTestApps {
    enum Role: String, CaseIterable, Sendable {
        case fields, vault, cover
    }

    static func bundleID(_ role: Role) -> String { "\(Brand.fixtureBundleID).mask-\(role.rawValue)" }

    /// Where each role's window goes, Quartz global points on the main display.
    static func frame(_ role: Role) -> CGRect {
        switch role {
        case .fields: CGRect(x: 120, y: 160, width: 460, height: 360)
        case .vault: CGRect(x: 640, y: 160, width: 360, height: 300)
        case .cover: CGRect(x: 820, y: 300, width: 300, height: 260)
        }
    }

    // MARK: Preconditions

    /// True when live tests are on and this process may read other apps' UI
    /// and capture windows; otherwise prints SKIPPED with the reason.
    /// `fixture`: the test also needs FixtureApp (`ZY_FIXTURE_APP`).
    static func ready(_ test: String, capture: Bool = true, fixture: Bool = false) -> Bool {
        guard LiveTests.ready(test) else { return false }
        if fixture, let reason = FixtureAppSession.unavailableReason {
            printSkipped(test, reason: reason)
            return false
        }
        if !AXIsProcessTrusted() {
            printSkipped(test, reason: "no Accessibility permission")
            return false
        }
        if capture && !CGPreflightScreenCaptureAccess() {
            printSkipped(test, reason: "no Screen Recording permission")
            return false
        }
        if NSScreen.screens.isEmpty {
            printSkipped(test, reason: "no display")
            return false
        }
        return true
    }

    // MARK: Building

    private static let buildLock = NSLock()
    nonisolated(unsafe) private static var built: [Role: URL]?

    struct BuildFailed: Error, CustomStringConvertible {
        var description: String
    }

    /// The three app bundles, built if the source changed.
    static func apps() throws -> [Role: URL] {
        buildLock.lock()
        defer { buildLock.unlock() }
        if let built { return built }
        let hash = String(format: "%016llx", fnv1a(source + "\(Role.allCases.map(bundleID))"))
        let dir = FixtureCapture.root.appending(path: "build/test-apps/\(hash)")
        let binary = dir.appending(path: "MaskTestApp")
        let fm = FileManager.default
        if !fm.isExecutableFile(atPath: binary.path) {
            try? fm.removeItem(at: dir)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let src = dir.appending(path: "main.swift")
            try source.write(to: src, atomically: true, encoding: .utf8)
            try run("/usr/bin/xcrun", ["--sdk", "macosx", "swiftc", "-O", "-swift-version", "5", "-o", binary.path, src.path,
                                       "-framework", "AppKit", "-framework", "WebKit"])
        }
        var out: [Role: URL] = [:]
        for role in Role.allCases {
            let app = dir.appending(path: "MaskTest-\(role.rawValue).app")
            let exe = app.appending(path: "Contents/MacOS/MaskTestApp")
            if !fm.isExecutableFile(atPath: exe.path) {
                try fm.createDirectory(at: exe.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.copyItem(at: binary, to: exe)
                let plist: [String: Any] = [
                    "CFBundleIdentifier": bundleID(role), "CFBundleExecutable": "MaskTestApp",
                    "CFBundleName": "MaskTest-\(role.rawValue)", "CFBundlePackageType": "APPL",
                    "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1", "LSMinimumSystemVersion": "26.0",
                    "NSPrincipalClass": "NSApplication", "NSHighResolutionCapable": true,
                ]
                let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                try data.write(to: app.appending(path: "Contents/Info.plist"))
                try run("/usr/bin/codesign", ["--force", "--sign", "-", app.path])
            }
            out[role] = app
        }
        built = out
        return out
    }

    static func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(filePath: tool)
        p.arguments = args
        let errors = Pipe()
        p.standardOutput = FileHandle.nullDevice
        p.standardError = errors
        try p.run()
        let message = errors.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw BuildFailed(description: "\(tool) failed: " + String(decoding: message.suffix(2000), as: UTF8.self))
        }
    }

    static func fnv1a(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in s.utf8 {
            h ^= UInt64(b)
            h &*= 0x100_0000_01b3
        }
        return h
    }

    // MARK: Running

    /// One running test app.
    final class Running: @unchecked Sendable {
        let role: Role
        let pid: pid_t
        let target: TargetProcess

        init(role: Role, pid: pid_t, target: TargetProcess) {
            self.role = role
            self.pid = pid
            self.target = target
        }

        /// Quits it and waits until it is gone.
        func quit() {
            kill(pid, SIGCONT)
            kill(pid, SIGTERM)
            for _ in 0..<100 where ProcessLookup.isAlive(target) { usleep(50_000) }
            if ProcessLookup.isAlive(target) { kill(pid, SIGKILL) }
        }

        /// Its on-screen normal windows.
        var windows: [WindowInfo] { WindowStack.onScreen().filter { $0.ownerPID == pid && $0.layer == 0 } }
    }

    /// Quits every running copy of the test apps (left over from an earlier run).
    static func quitAll() {
        for role in Role.allCases {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID(role)) {
                ProcessLookup.target(pid: app.processIdentifier).map {
                    Running(role: role, pid: $0.pid, target: $0).quit()
                }
            }
        }
    }

    /// Opens a new instance through Launch Services, activated (`front`) or
    /// not, and waits until its window is on screen. Its window is ordered
    /// above the others either way. `frame` overrides the role's frame.
    static func launch(_ role: Role, front: Bool, frame custom: CGRect? = nil) throws -> Running {
        let app = try #require(try apps()[role])
        let before = Set(NSRunningApplication.runningApplications(withBundleIdentifier: bundleID(role)).map(\.processIdentifier))
        let f = custom ?? frame(role)
        var args = ["-n"]
        if !front { args.append("-g") }
        args += [app.path, "--args", role.rawValue, "\(Int(f.minX))", "\(Int(f.minY))", "\(Int(f.width))", "\(Int(f.height))"]
        try run("/usr/bin/open", args)
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            let now = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID(role)).map(\.processIdentifier)
            if let pid = now.first(where: { !before.contains($0) }), let target = ProcessLookup.target(pid: pid) {
                let running = Running(role: role, pid: pid, target: target)
                while Date() < deadline {
                    if !running.windows.isEmpty { return running }
                    usleep(100_000)
                }
                running.quit()
                break
            }
            usleep(100_000)
        }
        throw BuildFailed(description: "\(role.rawValue) test app did not show its window")
    }

    /// Makes the app step back so that another app is in front (its
    /// windows stay where they are).
    static func stepBack(_ app: Running) {
        kill(app.pid, SIGUSR1)
    }

    /// The process that owns the frontmost normal window among `pids`.
    static func topmost(of pids: Set<pid_t>) -> pid_t? {
        WindowStack.onScreen().first { $0.layer == 0 && pids.contains($0.ownerPID) }?.ownerPID
    }

    /// Waits up to `seconds` for `condition`.
    static func wait(_ seconds: Double, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if condition() { return true }
            usleep(50_000)
        }
        return condition()
    }

    // MARK: The program

    static let source = #"""
    import AppKit
    import WebKit

    // Test app for the password-mask tests: arguments are the role and the
    // window frame in Quartz global points (top-left origin).
    let args = CommandLine.arguments
    let role = args.count > 1 ? args[1] : "fields"
    func number(_ i: Int, _ fallback: CGFloat) -> CGFloat { args.count > i ? CGFloat(Double(args[i]) ?? Double(fallback)) : fallback }
    let qx = number(2, 120), qy = number(3, 160), w = number(4, 460), h = number(5, 360)

    final class Delegate: NSObject, NSApplicationDelegate {
        var window: NSWindow!
        var web: WKWebView?

        func applicationDidFinishLaunching(_ note: Notification) {
            let top = NSScreen.screens.first?.frame.maxY ?? 1000
            window = NSWindow(contentRect: NSRect(x: qx, y: top - qy - h, width: w, height: h),
                              styleMask: [.titled], backing: .buffered, defer: false)
            window.title = role
            let content = NSView(frame: NSRect(x: 0, y: 0, width: w, height: h))
            content.wantsLayer = true
            let colors: [String: NSColor] = [
                "fields": NSColor(srgbRed: 1, green: 0.96, blue: 0.75, alpha: 1),
                "vault": NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1),
                "cover": NSColor(srgbRed: 0, green: 1, blue: 1, alpha: 1),
            ]
            content.layer?.backgroundColor = (colors[role] ?? .white).cgColor
            window.contentView = content
            var first: NSView?
            if role == "fields" || role == "vault" {
                let secure = NSSecureTextField(frame: NSRect(x: 20, y: h - 70, width: 220, height: 26))
                secure.stringValue = "correct horse battery"
                secure.identifier = NSUserInterfaceItemIdentifier("secret")
                content.addSubview(secure)
                let plain = NSTextField(frame: NSRect(x: 260, y: h - 70, width: 160, height: 26))
                plain.stringValue = "plain text"
                content.addSubview(plain)
                first = secure
            }
            if role == "fields" {
                let page = WKWebView(frame: NSRect(x: 0, y: 0, width: w, height: h / 2))
                page.loadHTMLString("""
                <html><body style="margin:0;background:#fff5c0">
                <input id="pin" type="password" value="hunter2hunter2"
                 style="position:absolute;left:20px;top:30px;width:220px;height:28px;font-size:18px">
                <p style="position:absolute;left:280px;top:20px">web page</p>
                </body></html>
                """, baseURL: nil)
                content.addSubview(page)
                web = page
            }
            window.makeKeyAndOrderFront(nil)
            // Above the other windows even when not active (launched in the background).
            window.orderFrontRegardless()
            if let first { window.makeFirstResponder(first) }
            // SIGUSR1: step back, so that another app is in front.
            signal(SIGUSR1, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
            source.setEventHandler { NSApp.deactivate() }
            source.resume()
            signalSource = source
        }
        var signalSource: DispatchSourceSignal?
    }

    let app = NSApplication.shared
    let delegate = Delegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    app.run()
    """#
}
