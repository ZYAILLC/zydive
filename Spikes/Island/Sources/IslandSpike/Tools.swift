import AppKit
import SwiftUI

/// Command-line tools that need no window on screen: probe, render,
/// window metadata, command sender, self test.
@MainActor
enum Tools {
    // MARK: --probe

    /// Island height for each state, measured offscreen.
    static func heights(_ layout: IslandLayout, copy: Copy) -> [IslandState: CGFloat] {
        var out: [IslandState: CGFloat] = [:]
        for s in IslandState.allCases {
            let m = IslandModel(layout: layout, copy: copy)
            m.state = s
            let host = NSHostingView(rootView: IslandBody(model: m, state: s))
            out[s] = host.fittingSize.height
        }
        return out
    }

    static func probe(copy: Copy, extraSynthetic: Bool) -> [String: Any] {
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        var list = IslandController.screenMetrics().map { ($0, false) }
        if extraSynthetic {
            list.append((IslandLayout.syntheticNotch, true))
            list.append((IslandLayout.syntheticExternal, true))
        }
        let screens: [[String: Any]] = list.map { m, synthetic in
            let l = Placement.layout(for: m)
            let hs = heights(l, copy: copy)
            let panel = Placement.panelFrame(m, l)
            var states: [String: Any] = [:]
            for s in IslandState.allCases {
                let f = Placement.islandFrame(m, l, state: s, height: hs[s] ?? 0)
                states[s.rawValue] = ["cocoa": Log.rect(f), "quartz": Log.rect(Placement.quartz(f, primaryHeight: primaryH))]
            }
            return [
                "name": m.name, "synthetic": synthetic, "displayID": Int(m.displayID), "scale": Double(m.scale),
                "frame": Log.rect(m.frame), "visibleFrame": Log.rect(m.visibleFrame),
                "menuBarHeight": Double(m.menuBarHeight),
                "safeAreaInsetsTop": Double(m.safeAreaTop),
                "auxiliaryTopLeftArea": m.auxiliaryTopLeft.map(Log.rect) ?? [:],
                "auxiliaryTopRightArea": m.auxiliaryTopRight.map(Log.rect) ?? [:],
                "notchRect": Placement.notchRect(m).map(Log.rect) ?? [:],
                "style": l.style.rawValue,
                "panelFrame": Log.rect(panel),
                "panelFrameQuartz": Log.rect(Placement.quartz(panel, primaryHeight: primaryH)),
                "island": states,
            ]
        }
        return [
            "screens": screens,
            "primaryHeight": Double(primaryH),
            "mouseScreen": Int(IslandController.pickScreen(keeping: nil).displayID),
            "reduceMotion": NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            "panelLevel": IslandPanel.islandLevel.rawValue,
        ]
    }

    // MARK: --render

    struct Scene: View {
        @ObservedObject var model: IslandModel
        let metrics: ScreenMetrics

        var body: some View {
            let l = model.layout
            let notch = Placement.notchRect(metrics)
            ZStack(alignment: .top) {
                VStack(spacing: 0) { Color(hex: 0x174260); Color(hex: 0x102F47) }
                if l.style == .capsule && metrics.menuBarHeight > 0 {
                    Color(hex: 0x06121E, opacity: 0.55).frame(height: metrics.menuBarHeight).frame(maxHeight: .infinity, alignment: .top)
                }
                IslandRootView(model: model)
                if let n = notch {
                    // Where the hardware notch is, outlined in red so overlap shows.
                    UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8)
                        .fill(Color.black)
                        .overlay(UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8).stroke(Color.red.opacity(0.8), lineWidth: 1))
                        .frame(width: n.width, height: n.height)
                        .offset(x: n.midX - Placement.panelFrame(metrics, l).midX)
                }
            }
            .frame(width: l.panelSize.width, height: l.panelSize.height, alignment: .top)
        }
    }

    static func render(to dir: URL) throws -> [String] {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let real = IslandController.screenMetrics().first { Placement.notchRect($0) != nil }
        let notchMetrics = real ?? IslandLayout.syntheticNotch
        var written: [String] = []
        for lang in [Lang.en, .zh] {
            for (style, m) in [("notch", notchMetrics), ("capsule", IslandLayout.syntheticExternal)] {
                for s in IslandState.allCases {
                    let model = IslandModel(layout: Placement.layout(for: m), copy: .of(lang))
                    model.state = s
                    model.fixedElapsed = s == .confirm ? 9 : 5
                    let url = dir.appendingPathComponent("\(lang.rawValue)-\(style)-\(s.rawValue).png")
                    // Crop to the island plus room for its shadow.
                    let l = model.layout
                    let h = min(l.panelSize.height, l.topInset + (heights(l, copy: .of(lang))[s] ?? 0) + 56)
                    try png(Scene(model: model, metrics: m), size: l.panelSize, cropHeight: h, url: url)
                    written.append(url.path)
                }
            }
        }
        return written
    }

    /// Offscreen render through NSHostingView + cacheDisplay at 2x.
    static func png<V: View>(_ view: V, size: CGSize, cropHeight: CGFloat? = nil, url: URL) throws {
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            throw CocoaError(.fileWriteUnknown)
        }
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        var out = rep
        if let ch = cropHeight, ch < size.height, let full = rep.cgImage,
           let cropped = full.cropping(to: CGRect(x: 0, y: 0, width: full.width, height: Int(ch * 2))) {
            out = NSBitmapImageRep(cgImage: cropped)
        }
        guard let data = out.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: url)
    }

    // MARK: --windows <pid>

    /// Window metadata only (bounds, layer, owner, on-screen); no images.
    static func windows(pid: Int) -> [String: Any] {
        let list = (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]]) ?? []
        let mine = list.filter { pid == 0 || ($0[kCGWindowOwnerPID as String] as? Int) == pid }.map { w -> [String: Any] in
            let b = (w[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } ?? .null
            return [
                "number": w[kCGWindowNumber as String] as? Int ?? 0,
                "layer": w[kCGWindowLayer as String] as? Int ?? 0,
                "bounds": Log.rect(b),
                "onscreen": w[kCGWindowIsOnscreen as String] as? Bool ?? false,
                "alpha": w[kCGWindowAlpha as String] as? Double ?? 0,
                "sharingState": w[kCGWindowSharingState as String] as? Int ?? -1,
                "ownerPID": w[kCGWindowOwnerPID as String] as? Int ?? 0,
            ]
        }
        let front = NSWorkspace.shared.frontmostApplication
        return [
            "frontmost": ["bundleID": front?.bundleIdentifier ?? "", "pid": Int(front?.processIdentifier ?? 0)],
            "windows": pid == 0 ? [] : mine,
        ]
    }

    static func send(_ cmd: String) {
        DistributedNotificationCenter.default().postNotificationName(IslandController.commandName, object: cmd,
                                                                     userInfo: nil, deliverImmediately: true)
    }

    // MARK: --selftest

    static func selftest() -> (passed: Int, failures: [String]) {
        var passed = 0
        var failures: [String] = []
        func check(_ ok: Bool, _ what: String) { if ok { passed += 1 } else { failures.append(what) } }
        func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.01 }

        // Built-in notched MacBook display, as this Mac reports it.
        let nb = IslandLayout.syntheticNotch
        let n = Placement.notchRect(nb)
        check(n == CGRect(x: 771.5, y: 1085, width: 185, height: 32), "notch rect from auxiliary areas")
        let ln = Placement.layout(for: nb)
        check(ln.style == .notch && ln.topInset == 0, "notched screen uses notch style flush to top")
        check(ln.width(for: .idle) == 290, "idle width = max(185+100, 290)")
        check(ln.width(for: .listening) == 520 && ln.width(for: .acting) == 470 && ln.width(for: .confirm) == 470, "state widths")
        check(ln.headerHeight(for: .idle) == 32, "header height = notch height")
        let fi = Placement.islandFrame(nb, ln, state: .idle, height: 32)
        check(near(fi.maxY, 1117) && near(fi.midX, 864), "idle island flush to top, centred on notch")
        check(ln.sideWidth(for: .idle) > 17, "room for the mark beside the notch")

        // Wide notch (larger notch, e.g. a scaled resolution): width grows to notch + 2*50.
        var wide = nb
        wide.auxiliaryTopLeft = CGRect(x: 0, y: 1085, width: 700, height: 32)
        wide.auxiliaryTopRight = CGRect(x: 1028, y: 1085, width: 700, height: 32)
        let lw = Placement.layout(for: wide)
        check(lw.width(for: .idle) == 428 && lw.width(for: .listening) == 520, "width = max(notch + 100, design)")

        // Notched built-in placed left of a main external display (negative x), auxiliary areas global or local.
        var left = nb
        left.frame = CGRect(x: -1728, y: 200, width: 1728, height: 1117)
        left.visibleFrame = CGRect(x: -1728, y: 200, width: 1728, height: 1085)
        left.auxiliaryTopLeft = CGRect(x: -1728, y: 1285, width: 771.5, height: 32)
        left.auxiliaryTopRight = CGRect(x: -771.5, y: 1285, width: 771.5, height: 32)
        check(Placement.notchRect(left) == CGRect(x: -956.5, y: 1285, width: 185, height: 32), "notch rect, global auxiliary areas")
        left.auxiliaryTopLeft = CGRect(x: 0, y: 1085, width: 771.5, height: 32)
        left.auxiliaryTopRight = CGRect(x: 956.5, y: 1085, width: 771.5, height: 32)
        check(Placement.notchRect(left) == CGRect(x: -956.5, y: 1285, width: 185, height: 32), "notch rect, screen-local auxiliary areas")
        let pl = Placement.panelFrame(left, Placement.layout(for: left))
        check(pl.maxY == 1317 && pl.minX >= -1728 && near(pl.midX, -864), "panel on the left screen's top edge")

        // External display without a notch, menu bar showing.
        let ext = IslandLayout.syntheticExternal
        let le = Placement.layout(for: ext)
        check(le.style == .capsule && le.topInset == 25 + 12, "capsule 12 pt below a visible menu bar")
        check(le.width(for: .idle) == 360, "capsule idle width 360")
        let fe = Placement.islandFrame(ext, le, state: .idle, height: 44)
        check(near(fe.maxY, 1440 - 37) && near(fe.midX, 1728 + 1280), "capsule centred on the external screen")

        // Menu bar hidden (full-screen Space or auto-hide): 12 pt from the very top.
        var hidden = ext
        hidden.visibleFrame = ext.frame
        check(Placement.layout(for: hidden).topInset == 12, "capsule 12 pt from top when menu bar hidden")

        // safeAreaInsets.top without auxiliary areas is not treated as a notch.
        var odd = ext
        odd.safeAreaTop = 24
        check(Placement.notchRect(odd) == nil, "no auxiliary areas → no notch")

        // Hit testing: pass-through outside the rounded bottom corners.
        let r = CGRect(x: 0, y: 0, width: 290, height: 100)
        check(Placement.hit(CGPoint(x: 145, y: 50), island: r, layout: ln), "hit inside")
        check(!Placement.hit(CGPoint(x: 1, y: 1), island: r, layout: ln, slop: 0), "miss in rounded bottom-left corner")
        check(Placement.hit(CGPoint(x: 1, y: 99), island: r, layout: ln, slop: 0), "hit in square top-left corner under notch")
        check(!Placement.hit(CGPoint(x: 1, y: 99), island: r, layout: le, slop: 0), "miss in rounded top-left corner of capsule")
        check(!Placement.hit(CGPoint(x: 400, y: 50), island: r, layout: ln), "miss outside")

        // Panel always large enough for every state.
        for l in [ln, lw, le] {
            check(IslandState.allCases.allSatisfy { l.width(for: $0) <= l.panelSize.width - 2 * IslandLayout.shadowPad },
                  "panel wide enough (\(l.style.rawValue))")
        }
        return (passed, failures)
    }
}

/// `--fs-helper <seconds>`: a plain window that enters full screen (a new
/// Space), stays for `seconds`, leaves full screen and quits. Lets the
/// verify script check, by window metadata only, that the island stays on
/// screen over a full-screen app.
@MainActor
final class FullScreenHelper: NSObject, NSWindowDelegate {
    let window = NSWindow(contentRect: CGRect(x: 200, y: 200, width: 640, height: 400),
                          styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
    let seconds: Double

    init(seconds: Double) {
        self.seconds = seconds
        super.init()
        window.title = "Island spike full-screen helper"
        window.collectionBehavior = [.fullScreenPrimary]
        window.backgroundColor = NSColor(calibratedWhite: 0.2, alpha: 1)
        window.delegate = self
        window.isReleasedWhenClosed = false
    }

    func start() {
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.window.toggleFullScreen(nil) }
        // Never leave a stray full-screen Space behind.
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 15) { exit(2) }
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        Log.line("fs-entered", ["windowNumber": window.windowNumber])
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in self?.window.toggleFullScreen(nil) }
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        Log.line("fs-exited")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
    }
}
