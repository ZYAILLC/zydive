// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// Instant commands: a small English and Chinese grammar matched before any
/// model call. A match becomes ordinary command lines, which run through the
/// safety gate and the run mode exactly like lines a model wrote. No model,
/// network or key is needed for a match.
public enum Instant {
    /// "again" and "再来一次" repeat a scroll only this many seconds after it.
    public static let repeatWindow = 15.0
    /// One scroll notch: 3 lines of 40 px in screenshot space.
    public static let notchPixels = 120
    public static let defaultNotches = 3
    public static let maxNotches = 30
    /// A page: this much of the frame height, so a little context stays.
    public static let pageFraction = 0.85
    public static let maxPages = 10
    /// Longest name in an English `open X`.
    public static let maxOpenNameChars = 60
    /// Longest X in "打开 X".
    public static let maxChineseOpenChars = 20

    /// The instant command `text` asks for, or nil (send it to the model).
    public static func match(_ text: String, context: InstantContext = InstantContext()) -> InstantIntent? {
        if ChineseInstant.applies(to: text), let intent = ChineseInstant.match(text, context) { return intent }
        return EnglishInstant.match(text, context)
    }

    /// Command lines for `intent` on a frame of `width` x `height` pixels.
    ///
    /// `pointer` is the user's pointer in that frame's pixels, or nil when it
    /// is unknown or outside the frame. Scrolls land at the pointer when
    /// known (so it does not jump), else at the frame centre. A click needs
    /// the pointer. `.stop` plans no line.
    public static func plan(
        _ intent: InstantIntent, width: Int, height: Int, pointer: (x: Int, y: Int)? = nil
    ) throws(InstantError) -> [String] {
        guard width > 0, height > 0 else { throw .noFrame }
        var p = pointer
        if let q = p, !(0..<width).contains(q.x) || !(0..<height).contains(q.y) { p = nil }
        let (x, y) = p ?? (width / 2, height / 2)
        switch intent {
        case .scroll(let dx, let dy):
            return ["scroll \(x) \(y) \(dx) \(dy)"]
        case .scrollPages(let pages):
            let size = max(notchPixels, Py.round(abs(pages) * Double(height) * pageFraction))
            return ["scroll \(x) \(y) 0 \(pages < 0 ? -size : size)"]
        case .repeatScroll(let dx, let dy, let scale):
            return ["scroll \(x) \(y) \(scaled(dx, scale)) \(scaled(dy, scale))"]
        case .press(let keys):
            return ["press " + keys.joined(separator: "+")]
        case .type(let text):
            return ["type " + CommandParser.quote(text)]
        case .open(let name):
            if let error = LinkCheck.error(name) { throw .openRefused(error) }
            if name.scalarCount > LineGrammar.maxOpenChars { throw .openTooLong }
            return ["open " + CommandParser.quote(name)]
        case .click(let button, let count):
            guard p != nil else { throw .pointerNotOnScreen }
            if count == 2 { return ["double \(x) \(y)"] }
            return ["click \(x) \(y)" + (button == .right ? " right" : "")]
        case .stop:
            return []
        }
    }

    /// `plan`, parsed: the lines the command runner takes, checked against
    /// the frame like a model's lines.
    public static func commands(
        _ intent: InstantIntent, width: Int, height: Int, pointer: (x: Int, y: Int)? = nil
    ) throws(InstantError) -> [ParsedLine] {
        let lines = try plan(intent, width: width, height: height, pointer: pointer)
        var out: [ParsedLine] = []
        for (i, line) in lines.enumerated() {
            guard let parsed = CommandParser.parse(line, width: width, height: height, index: i)?.parsed else {
                throw .unparsable(line)
            }
            out.append(parsed)
        }
        return out
    }

    /// A global point (Quartz, points) as pixels of the frame, or nil when it
    /// is not over the frame.
    public static func pointer(globalX gx: Double, globalY gy: Double, mapping: Mapping) -> (x: Int, y: Int)? {
        guard gx.isFinite, gy.isFinite, mapping.display.widthPt > 0, mapping.display.heightPt > 0 else { return nil }
        return mapping.toShot(gx, gy)
    }

    /// `v` times `k`, at least one 40 px line, same direction.
    static func scaled(_ v: Int, _ k: Double) -> Int {
        if v == 0 { return 0 }
        let size = max(40, Py.round(Double(abs(v)) * k))
        return v < 0 ? -size : size
    }
}
