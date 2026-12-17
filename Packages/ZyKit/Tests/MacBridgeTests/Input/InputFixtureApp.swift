import AppKit
import ApplicationServices
import Foundation
import Testing

@testable import MacBridge

/// A small test app, compiled from the source below the first time a live
/// input test needs it, and launched as a separate process (input is never
/// sent to the test's own process). It never activates itself: it is an
/// accessory app whose window sits above other windows, so the app
/// the user has in front stays in front. It logs what it receives as JSON
/// lines and quits when the test process goes away.
///
/// Arguments: LOG X Y W H [cover]. X, Y, W, H are Quartz global points of
/// the window's content; `cover` makes a plain borderless window that only
/// covers part of another fixture.
final class InputFixtureApp {
    let process: Process
    let logURL: URL
    let pid: pid_t

    private init(process: Process, logURL: URL) {
        self.process = process
        self.logURL = logURL
        self.pid = process.processIdentifier
    }

    deinit { terminate() }

    /// Quits the fixture. Polls instead of `waitUntilExit`, which can miss
    /// the exit when called from another thread than the one that launched it.
    func terminate() {
        defer { try? FileManager.default.removeItem(at: logURL) }
        guard process.isRunning else { return }
        process.terminate()
        for _ in 0..<200 where process.isRunning { usleep(10_000) }
        if process.isRunning { kill(pid, SIGKILL) }
    }

    /// Lines of the log, decoded.
    var log: [[String: Any]] {
        guard let text = try? String(contentsOf: logURL, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
    }

    func events(_ name: String) -> [[String: Any]] { log.filter { $0["event"] as? String == name } }

    /// Waits up to `seconds` (real time: the app is a real process) for `check`.
    func waitFor(_ seconds: Double = 2, _ check: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if check() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return check()
    }

    /// Waits until this fixture's window is what is on top at `p`. Other
    /// software on the Mac may switch Spaces or animate windows meanwhile;
    /// the tests act only once the fixture is really visible there.
    func waitOnTop(at p: CGPoint, seconds: Double = 3) async -> Bool {
        await waitFor(seconds) {
            WindowStack.onScreenForInput().first { $0.alpha > 0 && $0.bounds.contains(p) }?.ownerPID == pid
        }
    }

    // MARK: - Accessibility (the test reads the fixture's state)

    var app: AXUIElement { AXUIElementCreateApplication(pid) }

    func element(_ identifier: String) -> AXUIElement? {
        func find(_ e: AXUIElement, _ depth: Int) -> AXUIElement? {
            if Self.string(e, kAXIdentifierAttribute) == identifier { return e }
            guard depth < 14, let kids = Self.attr(e, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
            for k in kids { if let f = find(k, depth + 1) { return f } }
            return nil
        }
        return find(app, 0)
    }

    func frame(_ identifier: String) -> CGRect? {
        guard let e = element(identifier), let p = Self.attr(e, kAXPositionAttribute), let s = Self.attr(e, kAXSizeAttribute)
        else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(unsafeDowncast(p, to: AXValue.self), .cgPoint, &point)
        AXValueGetValue(unsafeDowncast(s, to: AXValue.self), .cgSize, &size)
        return CGRect(origin: point, size: size)
    }

    func value(_ identifier: String) -> String? { element(identifier).flatMap { Self.string($0, kAXValueAttribute) } }

    static func attr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }

    static func string(_ e: AXUIElement, _ name: String) -> String? { attr(e, name) as? String }

    // MARK: - Build and launch

    static let buildLock = NSLock()

    /// The compiled fixture, built once per source version.
    static func executable() throws -> URL {
        buildLock.lock()
        defer { buildLock.unlock() }
        let dir = FileManager.default.temporaryDirectory.appending(path: "zy-input-fixture-\(source.utf8.count)-\(stableHash)")
        let exe = dir.appending(path: "InputFixture")
        if FileManager.default.isExecutableFile(atPath: exe.path) { return exe }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let src = dir.appending(path: "main.swift")
        try source.write(to: src, atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = URL(filePath: "/usr/bin/xcrun")
        p.arguments = ["--sdk", "macosx", "swiftc", "-O", "-suppress-warnings", src.path, "-o", exe.path + ".tmp"]
        let errors = Pipe()
        p.standardError = errors
        p.standardOutput = errors
        try p.run()
        let output = errors.fileHandleForReading.readDataToEndOfFile()
        while p.isRunning { usleep(10_000) }
        guard p.terminationStatus == 0 else {
            throw FixtureError.buildFailed(String(decoding: output, as: UTF8.self))
        }
        try FileManager.default.moveItem(at: URL(filePath: exe.path + ".tmp"), to: exe)
        return exe
    }

    /// FNV-1a of the source, stable across runs (String.hashValue is not).
    static var stableHash: String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in source.utf8 {
            h ^= UInt64(b)
            h = h &* 0x100_0000_01b3
        }
        return String(h, radix: 36)
    }

    enum FixtureError: Error, CustomStringConvertible {
        case buildFailed(String)
        case notReady

        var description: String {
            switch self {
            case .buildFailed(let out): "fixture build failed: \(out)"
            case .notReady: "fixture did not open its window"
            }
        }
    }

    /// Launches a fixture whose window content is at `rect` (Quartz global
    /// points) and waits until its window is up.
    static func launch(_ rect: CGRect, cover: Bool = false) async throws -> InputFixtureApp {
        let exe = try executable()
        let log = FileManager.default.temporaryDirectory.appending(path: "zy-input-fixture-\(UUID().uuidString).jsonl")
        let p = Process()
        p.executableURL = exe
        p.arguments = [log.path, "\(rect.minX)", "\(rect.minY)", "\(rect.width)", "\(rect.height)"] + (cover ? ["cover"] : [])
        try p.run()
        let fixture = InputFixtureApp(process: p, logURL: log)
        guard await fixture.waitFor(10, { !fixture.events("ready").isEmpty }) else {
            fixture.terminate()
            throw FixtureError.notReady
        }
        // Wait until the window server lists the window where it was asked for.
        let pid = fixture.pid
        let listed = await fixture.waitFor(5) {
            CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                .map { ($0 as? [[String: Any]] ?? []).contains { ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid } }
                ?? false
        }
        guard listed else {
            fixture.terminate()
            throw FixtureError.notReady
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        return fixture
    }

    static let source = #"""
        import AppKit

        let args = CommandLine.arguments
        let logPath = args[1]
        let quartz = NSRect(x: Double(args[2])!, y: Double(args[3])!, width: Double(args[4])!, height: Double(args[5])!)
        let cover = args.count > 6 && args[6] == "cover"
        let mainHeight = NSScreen.screens.first?.frame.height ?? 1000
        let contentRect = NSRect(x: quartz.minX, y: mainHeight - quartz.maxY, width: quartz.width, height: quartz.height)
        // Above other apps' panels, menus and input method windows while a test
        // runs (a second or two), so what the test aims at is not covered.
        let level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + (cover ? 1 : 0))

        func log(_ dict: [String: Any]) {
            var d = dict
            d["t"] = ProcessInfo.processInfo.systemUptime
            guard let data = try? JSONSerialization.data(withJSONObject: d, options: [.sortedKeys]) else { return }
            let line = data + Data("\n".utf8)
            if let h = FileHandle(forWritingAtPath: logPath) {
                h.seekToEndOfFile()
                h.write(line)
                try? h.close()
            } else {
                FileManager.default.createFile(atPath: logPath, contents: line)
            }
        }

        /// A plain view that logs pointer and key events (no accessibility actions).
        final class Pad: NSView {
            override var acceptsFirstResponder: Bool { true }
            override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
            override func draw(_ r: NSRect) { NSColor.systemTeal.setFill(); bounds.fill() }
            override func mouseDown(with e: NSEvent) {
                let p = convert(e.locationInWindow, from: nil)
                log(["event": "pad_down", "x": p.x, "y": bounds.height - p.y, "count": e.clickCount])
            }
            override func mouseUp(with e: NSEvent) { log(["event": "pad_up", "count": e.clickCount]) }
            override func rightMouseDown(with e: NSEvent) { log(["event": "pad_right"]) }
            override func keyDown(with e: NSEvent) { log(["event": "pad_key", "chars": e.characters ?? ""]) }
            override func isAccessibilityElement() -> Bool { true }
            override func accessibilityRole() -> NSAccessibility.Role? { .group }
            override func accessibilityIdentifier() -> String { "pad" }
        }

        /// Text that only changes through key events: accessibility writes are not offered.
        final class KeysOnlyText: NSTextView {
            override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
                let name = NSStringFromSelector(selector)
                if name.hasPrefix("setAccessibilityValue") || name.hasPrefix("setAccessibilitySelectedText") { return false }
                return super.isAccessibilitySelectorAllowed(selector)
            }
            override func accessibilityIsAttributeSettable(_ attribute: NSAccessibility.Attribute) -> Bool {
                if attribute == .value || attribute == .selectedText { return false }
                return super.accessibilityIsAttributeSettable(attribute)
            }
            override func setAccessibilityValue(_ v: Any?) {}
            override func setAccessibilitySelectedText(_ t: String?) {}
            override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        }

        /// Text that claims to take accessibility writes but ignores them.
        final class IgnoresWrites: NSTextView {
            override func setAccessibilityValue(_ v: Any?) { log(["event": "ignored_write"]) }
            override func setAccessibilitySelectedText(_ t: String?) { log(["event": "ignored_write"]) }
        }

        /// A text-like element that takes focus but ignores every key.
        final class Frozen: NSView {
            override var acceptsFirstResponder: Bool { true }
            override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
            override func keyDown(with e: NSEvent) { log(["event": "frozen_key"]) }
            override func draw(_ r: NSRect) { NSColor.systemGray.setFill(); bounds.fill() }
            override func isAccessibilityElement() -> Bool { true }
            override func accessibilityRole() -> NSAccessibility.Role? { .textArea }
            override func accessibilityValue() -> Any? { "fixed" }
            override func accessibilityIdentifier() -> String { "frozen" }
            override func isAccessibilityFocused() -> Bool { window?.firstResponder === self }
            override func setAccessibilityFocused(_ f: Bool) { if f { window?.makeFirstResponder(self) } }
            override func accessibilityIsAttributeSettable(_ attribute: NSAccessibility.Attribute) -> Bool {
                attribute == .focused
            }
        }

        final class Delegate: NSObject, NSApplicationDelegate, NSTextFieldDelegate, NSTextViewDelegate {
            var window: NSWindow!
            var field: NSTextField!
            var keys: KeysOnlyText!
            var ignores: IgnoresWrites!
            var scroll: NSScrollView!

            /// A frame given from the content's top-left corner.
            func at(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> NSRect {
                NSRect(x: x, y: quartz.height - y - h, width: w, height: h)
            }

            func applicationDidFinishLaunching(_ n: Notification) {
                if cover {
                    window = NSWindow(contentRect: contentRect, styleMask: [.borderless], backing: .buffered, defer: false)
                    window.backgroundColor = .systemOrange
                    window.level = level
                    window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
                    window.orderFrontRegardless()
                    log(["event": "ready", "pid": Int(getpid())])
                    return
                }
                window = NSWindow(contentRect: contentRect, styleMask: [.titled], backing: .buffered, defer: false)
                window.title = "Input Fixture"
                window.level = level
                window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
                let root = NSView(frame: NSRect(origin: .zero, size: quartz.size))
                window.contentView = root

                let button = NSButton(title: "Press Me", target: self, action: #selector(pressed))
                button.frame = at(20, 20, 120, 30)
                button.setAccessibilityIdentifier("press-button")
                root.addSubview(button)

                field = NSTextField(frame: at(160, 22, 220, 24))
                field.setAccessibilityIdentifier("name-field")
                field.delegate = self
                root.addSubview(field)

                root.addSubview(Pad(frame: at(20, 70, 160, 80)))

                let ks = NSScrollView(frame: at(200, 70, 220, 80))
                keys = KeysOnlyText(frame: NSRect(origin: .zero, size: ks.contentSize))
                keys.setAccessibilityIdentifier("keys-only")
                keys.delegate = self
                ks.documentView = keys
                root.addSubview(ks)

                let iw = NSScrollView(frame: at(20, 170, 180, 60))
                ignores = IgnoresWrites(frame: NSRect(origin: .zero, size: iw.contentSize))
                ignores.setAccessibilityIdentifier("ignores-writes")
                ignores.delegate = self
                iw.documentView = ignores
                root.addSubview(iw)

                root.addSubview(Frozen(frame: at(220, 170, 200, 60)))

                scroll = NSScrollView(frame: at(20, 250, 200, 130))
                scroll.hasVerticalScroller = true
                let doc = NSView(frame: NSRect(x: 0, y: 0, width: 180, height: 3000))
                scroll.documentView = doc
                scroll.setAccessibilityIdentifier("list")
                scroll.contentView.postsBoundsChangedNotifications = true
                doc.scroll(NSPoint(x: 0, y: 1500))
                NotificationCenter.default.addObserver(
                    forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        log(["event": "scroll", "y": self.scroll.contentView.bounds.origin.y])
                    }
                }
                root.addSubview(scroll)

                window.orderFrontRegardless()
                log(["event": "ready", "pid": Int(getpid()), "window": window.windowNumber])
            }

            @objc func pressed() { log(["event": "button"]) }
            func controlTextDidChange(_ n: Notification) { log(["event": "field", "value": field.stringValue]) }
            func textDidChange(_ n: Notification) {
                guard let view = n.object as? NSTextView else { return }
                log(["event": view === keys ? "keys_text" : "ignores_text", "value": view.string])
            }
            func applicationDidBecomeActive(_ n: Notification) { log(["event": "activated"]) }
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = Delegate()
        app.delegate = delegate
        // Quit with the test process.
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in if getppid() == 1 { exit(0) } }
        app.run()
        """#
}
