import AppCore
import AppKit
import ApplicationServices
import Foundation
import LegacyCapture
import ScreenCaptureKit
import TestSupport
import Testing

@testable import MacBridge

/// The drawing layer on the real displays over a FixtureApp the test
/// starts: the panels reach the screen and ignore the mouse, drawings land
/// on the fixture's button and follow its window when it moves (moved
/// through accessibility, no input events), and go when the app quits.
/// It puts windows on screen, so it runs only with `ZY_LIVE_TESTS=1`
/// (`ZY_LIVE_TESTS=1 scripts/e2e.sh --filter DrawOverlayEndToEndTests`). With
/// Screen Recording permission it also captures the test's own panel (only
/// that window) and checks the drawn pixels.
@MainActor @Suite(.serialized, .liveExclusive) struct DrawOverlayEndToEndTests {
    nonisolated static let reason: String? = {
        guard LiveTests.ready("DrawOverlayEndToEndTests") else { return LiveTests.offReason }
        let reason = FixtureAppSession.unavailableReason
        if let reason { printSkipped("DrawOverlayEndToEndTests", reason: reason) }
        return reason
    }()

    nonisolated static var skipComment: Comment { Comment(rawValue: reason ?? "") }

    @Test(.enabled(if: reason == nil, skipComment))
    func drawingsShowOverFixtureAppFollowItsWindowAndGoWithIt() async throws {
        let app = try #require(FixtureAppSession.appURL)
        let fixture = try await FixtureAppSession(app: app)
        defer { fixture.terminate() }
        let ax = FixtureAX(pid: fixture.pid)
        // The main window, which holds the button the box is drawn on.
        let windowElement = try await ax.waitForElement("window-main")
        let window = AXNode(windowElement)
        let start = try #require(window.frame)
        let button = AXNode(try await ax.waitForElement("search-button"))
        let buttonFrame = try #require(button.frame)
        let display = try #require(Displays.containing(CGPoint(x: start.midX, y: start.midY)))

        _ = NSApplication.shared
        let overlay = DrawOverlay()
        defer { overlay.hide() }
        let windowTarget = AXFollowTarget(node: window, key: 1, isWindow: true)
        try await overlay.draw(
            cmd(.box) {
                $0.element = ElementRef(number: 1, table: "live")
                $0.id = "button"
            }, on: DrawTarget(element: buttonFrame, follow: AXFollowTarget(node: button, key: 2, isWindow: false), window: windowTarget))
        let spot = CGPoint(x: start.minX + 60, y: start.minY + 80)
        try await overlay.draw(
            cmd(.circle) {
                $0.x = Int(spot.x - display.x)
                $0.y = Int(spot.y - display.y)
                $0.radius = 24
                $0.id = "spot"
                $0.keep = true
            },
            on: DrawTarget(
                mapping: Mapping(shotW: Int(display.widthPt), shotH: Int(display.heightPt), display: display), window: windowTarget))
        #expect(overlay.items.count == 2)

        // On screen (the window server lists a panel a moment after it is
        // ordered in), click-through, and known to the capture filter
        // (hidden from models).
        func onScreen() -> Set<UInt32> {
            Set(
                ((CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]) ?? [])
                    .compactMap { $0[kCGWindowNumber as String] as? UInt32 })
        }
        #expect(!overlay.windowIDs.isEmpty)
        #expect(await Self.within(seconds: 2) { overlay.windowIDs.allSatisfy { onScreen().contains($0) } })
        #expect(overlay.surfaces.allSatisfy { ($0 as? DrawPanel)?.ignoresMouseEvents == true })
        #expect(OwnWindows.drawLayer().ids == overlay.windowIDs)
        #expect(OwnWindows.drawLayer().visible == false)
        #expect(NSWorkspace.shared.frontmostApplication?.processIdentifier != getpid())

        if CGPreflightScreenCaptureAccess() {
            try await Task.sleep(for: .milliseconds(700))  // drawn on
            let panel = try #require(overlay.surfaces.compactMap { $0 as? DrawPanel }.first { $0.display.id == display.id })
            let image = try await Self.capture(panel)
            let circle = try #require(overlay.items.first { $0.name == "spot" }).place.rect
            let top = CGPoint(x: circle.midX - display.x, y: circle.minY - display.y)
            let px = Self.pixel(image, at: top, scale: Double(image.width) / display.widthPt)
            #expect(px.b > 180 && px.r < 90 && px.a > 200, "rim pixel \(px)")
        } else {
            printSkipped("DrawOverlayEndToEndTests pixel check", reason: "no Screen Recording permission for the test process")
        }

        // Move the fixture's window through accessibility (no input events).
        // The overlay follows on its own (8 times a second) and when asked.
        let circleBefore = try #require(overlay.items.first { $0.name == "spot" }).place.rect
        let boxBefore = try #require(overlay.items.first { $0.name == "button" }).place.rect
        var moved = CGPoint(x: start.minX + 60, y: start.minY + 40)
        let value = try #require(AXValueCreate(.cgPoint, &moved))
        #expect(AXUIElementSetAttributeValue(windowElement, kAXPositionAttribute as CFString, value) == .success)
        try await Task.sleep(for: .milliseconds(300))
        let dx = (window.frame?.minX ?? 0) - start.minX, dy = (window.frame?.minY ?? 0) - start.minY
        #expect(abs(dx - 60) < 2 && abs(dy - 40) < 2)
        await overlay.track()
        let circleAfter = try #require(overlay.items.first { $0.name == "spot" }).place.rect
        let boxAfter = try #require(overlay.items.first { $0.name == "button" }).place.rect
        #expect(abs(circleAfter.minX - circleBefore.minX - dx) < 1 && abs(circleAfter.minY - circleBefore.minY - dy) < 1)
        #expect(abs(boxAfter.minX - boxBefore.minX - dx) < 2 && abs(boxAfter.minY - boxBefore.minY - dy) < 2)

        // The app quits: its window and button are gone, and so are the drawings.
        fixture.terminate()
        try await Task.sleep(for: .milliseconds(500))
        await overlay.track()
        #expect(await Self.within(seconds: 2) { overlay.items.isEmpty })
    }

    /// Polls `condition` on the main actor every 20 ms for at most `seconds`.
    static func within(seconds: Double, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    /// Captures only the test's own panel.
    static func capture(_ panel: DrawPanel) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let window = try #require(content.windows.first { $0.windowID == panel.windowID })
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        config.width = Int(window.frame.width * 2)
        config.height = Int(window.frame.height * 2)
        config.showsCursor = false
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    static func pixel(_ image: CGImage, at p: CGPoint, scale: Double) -> RGBA {
        let w = image.width, h = image.height
        guard
            let ctx = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return RGBA(0, 0, 0, 0) }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let x = min(w - 1, max(0, Int(p.x * scale))), y = min(h - 1, max(0, Int(p.y * scale)))
        let bytes = ctx.data!.assumingMemoryBound(to: UInt8.self)
        // The bitmap's first row is the image's top row.
        let i = (y * w + x) * 4
        let a = Int(bytes[i + 3])
        guard a > 0 else { return RGBA(0, 0, 0, 0) }
        return RGBA(Int(bytes[i]) * 255 / a, Int(bytes[i + 1]) * 255 / a, Int(bytes[i + 2]) * 255 / a, a)
    }
}
