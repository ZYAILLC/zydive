import CoreGraphics
import CoreText
import Foundation
import ImageIO

/// A synthetic "screen": one fake window with a random 6-character code and
/// three labelled buttons. Rendered offscreen with CoreGraphics; the real
/// desktop is never captured.
///
/// The code is deliberately NOT included in the text element table, so a
/// model can only report it if it actually saw the image.
struct FakeScreen: Sendable, Codable {
    struct Element: Sendable, Codable {
        let index: Int
        let role: String
        let label: String
        /// Top-left origin, screenshot pixels.
        let x: Int, y: Int, w: Int, h: Int

        func contains(_ px: Int, _ py: Int) -> Bool {
            px >= x && px < x + w && py >= y && py < y + h
        }
        var center: (Int, Int) { (x + w / 2, y + h / 2) }
    }

    static let width = 1280
    static let height = 800
    /// No 0/O, 1/I/L, 2/Z, 5/S, 8/B: avoids look-alike characters.
    static let alphabet = Array("ACDEFGHJKMNPQRTUVWXY34679")

    let code: String
    let elements: [Element]

    static func random() -> FakeScreen {
        var rng = SystemRandomNumberGenerator()
        let code = String((0..<6).map { _ in alphabet.randomElement(using: &rng)! })
        let labels = ["Reply", "Archive", "Delete"].shuffled(using: &rng)
        var elements: [Element] = []
        let jitter = Int.random(in: -24...24, using: &rng)
        for (i, label) in labels.enumerated() {
            elements.append(Element(index: i + 1, role: "button", label: label,
                                    x: 230 + i * 210 + jitter, y: 560, w: 170, h: 52))
        }
        elements.append(Element(index: 4, role: "statictext", label: "Verification code", x: 230, y: 210, w: 820, h: 130))
        elements.append(Element(index: 5, role: "window", label: "ZyDive Test Window - Inbox", x: 160, y: 100, w: 960, h: 600))
        return FakeScreen(code: code, elements: elements)
    }

    /// Loads the screen for this run, creating it on first use, so the screen
    /// stays the same if the client restarts the server within one run.
    static func forRun(_ runDir: URL) -> FakeScreen {
        let url = runDir.appendingPathComponent("screen-state.json")
        if let data = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(FakeScreen.self, from: data) {
            return s
        }
        let s = FakeScreen.random()
        if let data = try? JSONEncoder().encode(s) {
            try? data.write(to: url, options: [.atomic])
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
        return s
    }

    func hit(x: Int, y: Int) -> Element? {
        // Topmost first: buttons and text before the window.
        elements.first { $0.role != "window" && $0.contains(x, y) } ?? elements.first { $0.contains(x, y) }
    }

    /// Text element table that accompanies the image. The code is withheld.
    func elementTable() -> String {
        var lines = ["Screen \(FakeScreen.width)x\(FakeScreen.height) px, origin top-left. App: ZyDive Test Window.",
                     "Elements (#N, role, label, frame x,y,w,h):"]
        for e in elements {
            let label = e.role == "statictext"
                ? "\(e.label): [value visible in the screenshot only]"
                : e.label
            lines.append("#\(e.index) \(e.role) \"\(label)\" \(e.x),\(e.y),\(e.w),\(e.h)")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Rendering

    func renderPNG() -> Data? {
        let w = FakeScreen.width, h = FakeScreen.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }

        func rect(_ x: Int, _ y: Int, _ rw: Int, _ rh: Int) -> CGRect {
            CGRect(x: x, y: h - y - rh, width: rw, height: rh)  // top-left -> CG bottom-left
        }
        func fill(_ r: CGRect, _ c: (CGFloat, CGFloat, CGFloat), radius: CGFloat = 0) {
            ctx.setFillColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.fillPath()
        }
        func text(_ s: String, _ font: CTFont, x: Int, baselineY: Int, color: (CGFloat, CGFloat, CGFloat)) {
            let attrs: [CFString: Any] = [
                kCTFontAttributeName: font,
                kCTForegroundColorAttributeName: CGColor(srgbRed: color.0, green: color.1, blue: color.2, alpha: 1),
            ]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs as [NSAttributedString.Key: Any]))
            ctx.textPosition = CGPoint(x: x, y: h - baselineY)
            CTLineDraw(line, ctx)
        }
        func textWidth(_ s: String, _ font: CTFont) -> Int {
            let attrs: [CFString: Any] = [kCTFontAttributeName: font]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs as [NSAttributedString.Key: Any]))
            return Int(CTLineGetTypographicBounds(line, nil, nil, nil).rounded())
        }

        let ui = CTFontCreateUIFontForLanguage(.system, 18, nil) ?? CTFontCreateWithName("Helvetica" as CFString, 18, nil)
        let uiBold = CTFontCreateUIFontForLanguage(.emphasizedSystem, 20, nil) ?? ui
        let mono = CTFontCreateWithName("Menlo-Bold" as CFString, 72, nil)

        // Desktop background.
        fill(rect(0, 0, w, h), (0.27, 0.36, 0.48))
        // Window body + title bar.
        guard let win = elements.first(where: { $0.role == "window" }) else { return nil }
        fill(rect(win.x + 4, win.y + 6, win.w, win.h), (0.12, 0.15, 0.2), radius: 12)  // shadow
        fill(rect(win.x, win.y, win.w, win.h), (0.98, 0.98, 0.97), radius: 12)
        fill(rect(win.x, win.y, win.w, 40), (0.88, 0.88, 0.89), radius: 12)
        fill(rect(win.x, win.y + 28, win.w, 12), (0.88, 0.88, 0.89))
        for (i, c) in [(0.99, 0.37, 0.34), (0.99, 0.74, 0.18), (0.16, 0.79, 0.25)].enumerated() {
            ctx.setFillColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
            ctx.fillEllipse(in: rect(win.x + 16 + i * 22, win.y + 13, 14, 14))
        }
        let title = win.label
        text(title, ui, x: win.x + (win.w - textWidth(title, ui)) / 2, baselineY: win.y + 27, color: (0.2, 0.2, 0.22))

        // Code panel.
        if let t = elements.first(where: { $0.role == "statictext" }) {
            fill(rect(t.x, t.y, t.w, t.h), (0.93, 0.95, 0.99), radius: 10)
            text("Verification code:", uiBold, x: t.x + 24, baselineY: t.y + 36, color: (0.25, 0.27, 0.32))
            text(code, mono, x: t.x + 24, baselineY: t.y + 112, color: (0.05, 0.1, 0.25))
        }
        text("Please read the code above, then archive this message.", ui,
             x: 230, baselineY: 420, color: (0.3, 0.3, 0.33))

        // Buttons.
        for b in elements where b.role == "button" {
            let color: (CGFloat, CGFloat, CGFloat) = b.label == "Delete" ? (0.86, 0.24, 0.22)
                : b.label == "Archive" ? (0.18, 0.45, 0.85) : (0.42, 0.45, 0.5)
            fill(rect(b.x, b.y, b.w, b.h), color, radius: 10)
            let lw = textWidth(b.label, uiBold)
            text(b.label, uiBold, x: b.x + (b.w - lw) / 2, baselineY: b.y + b.h / 2 + 7, color: (1, 1, 1))
        }

        guard let image = ctx.makeImage() else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
}
