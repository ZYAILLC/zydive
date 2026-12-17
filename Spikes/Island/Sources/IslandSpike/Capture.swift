import AppKit
import ScreenCaptureKit

/// Keeps the island out of frames sent to a model: the capture filter
/// excludes every on-screen window owned by this process, plus any window
/// ids registered in `OwnWindows`.
enum CaptureExclusion {
    static func ownWindows(in content: SCShareableContent, pid: pid_t = getpid()) -> [SCWindow] {
        let ids = OwnWindows.snapshot().excluded
        return content.windows.filter { $0.owningApplication?.processID == pid || ids.contains($0.windowID) }
    }

    static func filter(display: SCDisplay, content: SCShareableContent) -> SCContentFilter {
        SCContentFilter(display: display, excludingWindows: ownWindows(in: content))
    }

    /// Count of strongly magenta pixels (the debug marker) in an image.
    static func markerPixels(_ image: CGImage) -> Int {
        let w = image.width, h = image.height
        guard w > 0, h > 0, let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return -1 }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return -1 }
        let px = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        var n = 0
        for i in 0..<(w * h) {
            let r = px[i * 4], g = px[i * 4 + 1], b = px[i * 4 + 2]
            if r > 200 && g < 70 && b > 200 { n += 1 }
        }
        return n
    }
}

/// `--capture-test`: shows the island with a magenta marker, then captures
/// only the island's own rectangle three ways and counts marker pixels.
/// Nothing is saved; only the counts and a pass/fail are printed. Without
/// Screen Recording permission it reports that and stops (no prompt).
@MainActor
enum CaptureTest {
    static func run(_ c: IslandController) async -> [String: Any] {
        guard CGPreflightScreenCaptureAccess() else {
            return ["permitted": false, "result": "not permitted", "message": c.model.copy.screenRecordingOff]
        }
        c.model.marker = true
        c.panel.sharingType = .readOnly
        c.go(.acting, source: "capture-test")
        try? await Task.sleep(for: .milliseconds(900))
        let island = c.islandScreenRect
        let s = c.screen
        guard !island.isNull else { return ["permitted": true, "error": "island not laid out"] }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == s.displayID }) else {
                return ["permitted": true, "error": "display not found"]
            }
            let own = CaptureExclusion.ownWindows(in: content)
            // Capture only the island's rectangle (display-local, top-left points).
            let local = CGRect(x: island.minX - s.frame.minX, y: s.frame.maxY - island.maxY,
                               width: island.width, height: island.height)
            let config = SCStreamConfiguration()
            config.sourceRect = local
            config.width = Int(local.width * s.scale)
            config.height = Int(local.height * s.scale)
            config.showsCursor = false
            let all = SCContentFilter(display: display, excludingWindows: [])
            let control = try await SCScreenshotManager.captureImage(contentFilter: all, configuration: config)
            let excluded = try await SCScreenshotManager.captureImage(
                contentFilter: CaptureExclusion.filter(display: display, content: content), configuration: config)
            let controlN = CaptureExclusion.markerPixels(control)
            let excludedN = CaptureExclusion.markerPixels(excluded)
            // Does `sharingType = .none` alone keep the island out?
            c.panel.sharingType = .none
            try? await Task.sleep(for: .milliseconds(300))
            let none = try await SCScreenshotManager.captureImage(contentFilter: all, configuration: config)
            let noneN = CaptureExclusion.markerPixels(none)
            c.panel.sharingType = .readOnly
            c.model.marker = false
            return [
                "permitted": true,
                "ownWindowsFound": own.count,
                "ownWindowIDs": own.map { Int($0.windowID) },
                "islandRectDisplayLocal": Log.rect(local),
                "controlMarkerPixels": controlN,
                "excludedMarkerPixels": excludedN,
                "sharingNoneOnlyMarkerPixels": noneN,
                "sharingNoneHonored": noneN == 0,
                "pass": controlN > 0 && excludedN == 0,
            ]
        } catch {
            return ["permitted": true, "error": String(describing: error)]
        }
    }
}
