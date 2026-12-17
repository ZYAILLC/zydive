import AppKit
import Foundation

@testable import MacBridge

/// A small app for the live takeover tests, compiled from the source below
/// the first time it is needed and launched as a separate process. Its
/// window holds one pad that logs every press, drag, release, right click,
/// key and modifier change as JSON lines, in points from the pad's top-left
/// corner. It quits when the test process goes away. With `cover` it is a
/// plain window that only covers part of another fixture.
///
/// Arguments: LOG X Y W H [cover]; X, Y, W, H are Quartz global points of
/// the window's content.
final class TakeoverFixtureApp {
    let process: Process
    let logURL: URL
    let pid: pid_t
    /// The pad's frame, Quartz global points (the whole content): where the
    /// window really is once it is on screen. The system may move a titled
    /// window off the Dock, so this can differ from the frame asked for.
    private(set) var rect: CGRect

    private init(process: Process, logURL: URL, rect: CGRect) {
        self.process = process
        self.logURL = logURL
        self.pid = process.processIdentifier
        self.rect = rect
    }

    deinit { terminate() }

    func terminate() {
        defer { try? FileManager.default.removeItem(at: logURL) }
        guard process.isRunning else { return }
        process.terminate()
        for _ in 0..<200 where process.isRunning { usleep(10_000) }
        if process.isRunning { kill(pid, SIGKILL) }
    }

    var log: [[String: Any]] {
        guard let text = try? String(contentsOf: logURL, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
    }

    func events(_ name: String) -> [[String: Any]] { log.filter { $0["event"] as? String == name } }

    /// Waits up to `seconds` of real time (the app is a real process).
    func waitFor(_ seconds: Double = 2, _ check: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if check() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return check()
    }

    /// The pad point of a logged event, in global points.
    func globalPoint(_ e: [String: Any]) -> CGPoint? {
        guard let x = (e["x"] as? NSNumber)?.doubleValue, let y = (e["y"] as? NSNumber)?.doubleValue else { return nil }
        return CGPoint(x: rect.minX + x, y: rect.minY + y)
    }

    // MARK: - Build and launch

    static let buildLock = NSLock()

    static func executable() throws -> URL {
        buildLock.lock()
        defer { buildLock.unlock() }
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in source.utf8 {
            h ^= UInt64(b)
            h = h &* 0x100_0000_01b3
        }
        let dir = FileManager.default.temporaryDirectory.appending(path: "zy-input-fixture-takeover-\(String(h, radix: 36))")
        let exe = dir.appending(path: "TakeoverInputFixture")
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
        guard p.terminationStatus == 0 else { throw FixtureError.buildFailed(String(decoding: output, as: UTF8.self)) }
        try FileManager.default.moveItem(at: URL(filePath: exe.path + ".tmp"), to: exe)
        return exe
    }

    enum FixtureError: Error, CustomStringConvertible {
        case buildFailed(String)
        case notReady

        var description: String {
            switch self {
            case .buildFailed(let out): "takeover fixture build failed: \(out)"
            case .notReady: "takeover fixture did not open its window"
            }
        }
    }

    static func launch(_ rect: CGRect, cover: Bool = false) async throws -> TakeoverFixtureApp {
        let exe = try executable()
        let log = FileManager.default.temporaryDirectory.appending(path: "zy-input-fixture-takeover-\(UUID().uuidString).jsonl")
        let p = Process()
        p.executableURL = exe
        p.arguments = [log.path, "\(rect.minX)", "\(rect.minY)", "\(rect.width)", "\(rect.height)"] + (cover ? ["cover"] : [])
        try p.run()
        let fixture = TakeoverFixtureApp(process: p, logURL: log, rect: rect)
        guard await fixture.waitFor(10, { !fixture.events("ready").isEmpty }) else {
            fixture.terminate()
            throw FixtureError.notReady
        }
        if let ready = fixture.events("ready").first, let x = (ready["x"] as? NSNumber)?.doubleValue,
            let y = (ready["y"] as? NSNumber)?.doubleValue, let w = (ready["w"] as? NSNumber)?.doubleValue,
            let h = (ready["h"] as? NSNumber)?.doubleValue
        {
            fixture.rect = CGRect(x: x, y: y, width: w, height: h)
        }
        let pid = fixture.pid
        let listed = await fixture.waitFor(5) {
            WindowStack.onScreen().contains { $0.ownerPID == pid }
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
        // Above other apps' windows for the second or two a test runs.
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

        /// Logs pointer and key events, points from the top-left corner.
        final class Pad: NSView {
            override var acceptsFirstResponder: Bool { true }
            override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
            override func draw(_ r: NSRect) { NSColor.systemPurple.setFill(); bounds.fill() }
            func at(_ e: NSEvent) -> [String: Any] {
                let p = convert(e.locationInWindow, from: nil)
                return ["x": p.x, "y": bounds.height - p.y]
            }
            func mods(_ e: NSEvent) -> [String] {
                var out: [String] = []
                if e.modifierFlags.contains(.command) { out.append("cmd") }
                if e.modifierFlags.contains(.shift) { out.append("shift") }
                if e.modifierFlags.contains(.option) { out.append("option") }
                if e.modifierFlags.contains(.control) { out.append("control") }
                return out
            }
            override func mouseDown(with e: NSEvent) {
                window?.makeFirstResponder(self)
                log(at(e).merging(["event": "down", "count": e.clickCount]) { a, _ in a })
            }
            override func mouseDragged(with e: NSEvent) { log(at(e).merging(["event": "dragged"]) { a, _ in a }) }
            override func mouseUp(with e: NSEvent) { log(at(e).merging(["event": "up"]) { a, _ in a }) }
            override func rightMouseDown(with e: NSEvent) { log(at(e).merging(["event": "right_down"]) { a, _ in a }) }
            override func rightMouseUp(with e: NSEvent) { log(at(e).merging(["event": "right_up"]) { a, _ in a }) }
            override func keyDown(with e: NSEvent) {
                log(["event": "key", "chars": e.charactersIgnoringModifiers ?? "", "mods": mods(e)])
            }
            override func flagsChanged(with e: NSEvent) { log(["event": "flags", "mods": mods(e)]) }
            override func performKeyEquivalent(with e: NSEvent) -> Bool {
                guard !e.modifierFlags.intersection([.command, .control]).isEmpty else { return false }
                log(["event": "key", "chars": e.charactersIgnoringModifiers ?? "", "mods": mods(e)])
                return true
            }
        }

        final class Delegate: NSObject, NSApplicationDelegate {
            var window: NSWindow!
            func applicationDidFinishLaunching(_ n: Notification) {
                if cover {
                    window = NSWindow(contentRect: contentRect, styleMask: [.borderless], backing: .buffered, defer: false)
                    window.backgroundColor = .systemOrange
                } else {
                    window = NSWindow(contentRect: contentRect, styleMask: [.titled], backing: .buffered, defer: false)
                    window.title = "Takeover Fixture"
                    let pad = Pad(frame: NSRect(origin: .zero, size: quartz.size))
                    window.contentView = pad
                    window.makeFirstResponder(pad)
                }
                window.level = level
                window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
                window.orderFrontRegardless()
                // Where the content really is, Quartz global points: the
                // system may have moved the window off the Dock.
                let content = window.contentRect(forFrameRect: window.frame)
                log([
                    "event": "ready", "pid": Int(getpid()), "x": content.minX, "y": mainHeight - content.maxY,
                    "w": content.width, "h": content.height,
                ])
            }
            func applicationDidBecomeActive(_ n: Notification) {
                window.makeKey()
                log(["event": "activated"])
            }
        }

        let app = NSApplication.shared
        app.setActivationPolicy(cover ? .accessory : .regular)
        let delegate = Delegate()
        app.delegate = delegate
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in if getppid() == 1 { exit(0) } }
        app.run()
        """#
}
