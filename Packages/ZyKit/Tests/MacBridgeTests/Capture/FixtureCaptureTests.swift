import AppCore
import CoreGraphics
import Foundation
import ImageIO
import MacBridge
import TestSupport
import Testing

/// Real ScreenCaptureKit capture, of FixtureApp only and only in single-app
/// scope. Frames stay in memory: nothing is written or sent anywhere.
enum FixtureCapture {
    /// The repository root, from this file's location.
    static let root: URL = {
        var url = URL(filePath: #filePath)
        for _ in 0..<6 { url.deleteLastPathComponent() }
        return url
    }()

    /// The FixtureApp bundle built by `scripts/test.sh` (or `ZY_FIXTURE_APP`).
    static let executable: URL? = {
        var apps: [URL] = []
        if let path = ProcessInfo.processInfo.environment["ZY_FIXTURE_APP"] { apps.append(URL(filePath: path)) }
        for dir in ["build/DerivedData-check", "build/DerivedData"] {
            apps.append(root.appending(path: "\(dir)/Build/Products/Debug/FixtureApp.app"))
        }
        return apps.map { $0.appending(path: "Contents/MacOS/FixtureApp") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }()

    static func ready(_ test: String, needsApp: Bool = true) -> Bool {
        guard LiveTests.ready(test) else { return false }
        if !CGPreflightScreenCaptureAccess() {
            printSkipped(test, reason: "no Screen Recording permission")
            return false
        }
        if needsApp && executable == nil {
            printSkipped(test, reason: "FixtureApp is not built yet (scripts/test.sh builds it after the Swift tests)")
            return false
        }
        return true
    }

    /// Launches a new FixtureApp process.
    static func launch() throws -> (Process, TargetProcess) {
        struct NotBuilt: Error {}
        guard let app = FixtureCapture.executable else { throw NotBuilt() }
        let p = Process()
        p.executableURL = app
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        let target = try #require(ProcessLookup.target(pid: p.processIdentifier))
        return (p, target)
    }
}

/// Lets every frame through unmasked (FixtureApp only, in tests).
struct NoPasswordFields: FrameMasker {
    func contentChanged() {}
    func verdict(_ scope: FrameMaskScope) -> FrameMaskVerdict { .mask([]) }
}

@Suite(.serialized, .liveExclusive) struct FixtureCaptureTests {
    /// Sharing FixtureApp captures its windows only, cropped to them and black
    /// everywhere else; without a window nothing is captured at all; and the
    /// capture ends when FixtureApp quits.
    @Test(.enabled(if: FixtureCapture.ready("FixtureCaptureTests.sharingFixtureAppShowsOnlyItsWindows")))
    func sharingFixtureAppShowsOnlyItsWindows() async throws {
        let (process, target) = try FixtureCapture.launch()
        defer {
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
            }
        }
        let system = LiveCaptureSystem()
        var settings = ScreenCaptureSettings()
        settings.appWait = 3
        let capture = ScreenCapture(clock: SystemSessionClock(), masker: NoPasswordFields(), settings: settings)
        let log = EventLog(capture.events)

        do {
            try await capture.start(app: target)
        } catch CaptureError.noCapturableWindow {
            // FixtureApp shows no window: refused, and nothing else is captured instead.
            #expect(system.windows(of: target.pid).isEmpty)
            await settle()
            #expect(log.all.isEmpty)
            return
        }

        #expect(await eventually(5) { log.frameCount > 0 })
        let frame = try #require(log.lastFrame)
        let windows = system.windows(of: target.pid).filter { $0.w >= 8 && $0.h >= 8 }
        #expect(!windows.isEmpty && (frame.windowCount ?? 0) >= 1)
        #expect(max(frame.width, frame.height) <= 1280)
        // The frame is the crop around the windows (8 pt padding), not the display.
        let area = frame.mapping.display
        let display = try #require(system.displays().first { $0.id == area.id })
        #expect(area.widthPt <= display.widthPt && area.heightPt <= display.heightPt)
        let x0 = windows.map(\.x).min()!, y0 = windows.map(\.y).min()!
        let x1 = windows.map { $0.x + $0.w }.max()!, y1 = windows.map { $0.y + $0.h }.max()!
        #expect(area.x >= max(display.x, x0 - 9) && area.y >= max(display.y, y0 - 9))
        #expect(area.x + area.widthPt <= min(display.x + display.widthPt, x1 + 9))
        #expect(area.y + area.heightPt <= min(display.y + display.heightPt, y1 + 9))

        // Outside the windows every pixel is black (3 px kept clear of the edges for JPEG ringing).
        let src = try #require(CGImageSourceCreateWithData(frame.jpeg as CFData, nil))
        let cg = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        let w = cg.width, h = cg.height
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = try #require(CGContext(data: &rgba, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let rects = CaptureSource.maskRects(windows: windows, mapping: frame.mapping).map { $0.expanded(by: 3) }
        var lit = 0
        for y in 0..<h {
            for x in 0..<w where !rects.contains(where: { $0.contains(x: x, y: y) }) {
                let o = (y * w + x) * 4
                if Int(rgba[o]) + Int(rgba[o + 1]) + Int(rgba[o + 2]) > 60 { lit += 1 }
            }
        }
        #expect(lit == 0)

        // FixtureApp quits: capture ends and does not move on to anything else.
        process.terminate()
        process.waitUntilExit()
        #expect(await eventually(5) { log.states.contains(.failed(.targetExited)) })
        await capture.stop()
    }

    /// This app's own process is never shared.
    @Test(.enabled(if: FixtureCapture.ready("FixtureCaptureTests.ownProcessIsNeverShared", needsApp: false)))
    func ownProcessIsNeverShared() async throws {
        let me = try #require(ProcessLookup.target(pid: getpid()))
        let capture = ScreenCapture(clock: SystemSessionClock(), masker: NoPasswordFields())
        await #expect(throws: CaptureError.ownProcess) { try await capture.start(app: me) }
    }
}
