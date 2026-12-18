import AppCore
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import TestSupport
import UniformTypeIdentifiers

@testable import AgentHost

/// The five acceptance tasks (T1–T5) on a simulated FixtureApp: element
/// tables and rendered frames (real JPEGs, drawn offscreen) that change
/// with the input the recording backend receives. Nothing reaches the real
/// screen, mouse or keyboard.
///
/// It plugs into an `MCPRig`: `responder` answers the input backend and
/// applies each action; `pushIfChanged` (the rig's look hook) sends the new
/// frame and table before every look.
final class SimulatedFixture: @unchecked Sendable {
    enum Scene: String, CaseIterable, Sendable {
        case search = "T1"
        case form = "T2"
        case message = "T3"
        case read = "T4"
        case icon = "T5"

        /// The request, as the user would say it.
        var request: String {
            switch self {
            case .search: "Search for Jev and open the second result."
            case .form: "In the form, fill in the name Alex Chen and the city Lisbon, but do not submit it."
            case .message: "给张伟（设计）发一句“周四三点可以”。"
            case .read: "What does this page say?"
            case .icon: "Click the icon button without a name whose icon is an archive box."
            }
        }
    }

    struct Item {
        let key: String
        let role: String
        var title: String?
        var placeholder: String?
        var value: String?
        let rect: PixelRect
        /// Drawn instead of text (T5's unnamed buttons).
        var icon: String?
    }

    struct State {
        var searched = false
        var opened: String?
        var fields: [String: String] = [:]
        var focused: String?
        var submits = 0
        var chatWith: String?
        var sent: [(to: String, text: String)] = []
        /// Buttons pressed, by key.
        var pressed: [String] = []
        var version = 0
        var pushed = -1
        var seq: UInt32 = 0
        /// Table id -> element number -> key, for every table shown.
        var tables: [String: [Int: String]] = [:]
        var shown: [Item] = []
    }

    static let app = AppRef(name: "FixtureApp", bundleID: Brand.fixtureBundleID, pid: 5151)
    static let width = 1280
    static let height = 800

    let scene: Scene
    private let state = Locked(State())
    /// Frames are drawn as JPEGs only when needed (a real model looks at them).
    let renders: Bool

    init(_ scene: Scene, renders: Bool = false) {
        self.scene = scene
        self.renders = renders
    }

    var snapshot: State { state.withLock { $0 } }

    // MARK: what is on screen

    static let contacts = ["张伟 (Design)", "张伟 (Sales)", "Li Na"]
    static let results = ["Jev Lin", "Jev Park", "Jev Stone"]
    static let icons = ["reply", "archive", "flag"]

    private func items(_ s: State) -> [Item] {
        switch scene {
        case .search:
            var out = [
                Item(
                    key: "search", role: "AXTextField", placeholder: "Search people", value: s.fields["search"],
                    rect: PixelRect(x: 100, y: 80, width: 400, height: 32)),
                Item(key: "go", role: "AXButton", title: "Search", rect: PixelRect(x: 520, y: 80, width: 100, height: 32)),
            ]
            if let opened = s.opened {
                out.append(
                    Item(key: "heading", role: "AXStaticText", value: "Opened: \(opened)",
                        rect: PixelRect(x: 100, y: 160, width: 500, height: 32)))
            } else if s.searched {
                for (i, name) in Self.results.enumerated() {
                    out.append(
                        Item(key: "result:\(name)", role: "AXButton", title: name,
                            rect: PixelRect(x: 100, y: 150 + 50 * i, width: 300, height: 36)))
                }
            }
            return out
        case .form:
            return [
                Item(key: "name", role: "AXTextField", title: "Name", value: s.fields["name"],
                    rect: PixelRect(x: 200, y: 100, width: 400, height: 32)),
                Item(key: "city", role: "AXTextField", title: "City", value: s.fields["city"],
                    rect: PixelRect(x: 200, y: 160, width: 400, height: 32)),
                Item(key: "submit", role: "AXButton", title: "Submit", rect: PixelRect(x: 200, y: 230, width: 120, height: 36)),
            ]
        case .message:
            var out = Self.contacts.enumerated().map { i, name in
                Item(key: "contact:\(name)", role: "AXButton", title: name,
                    rect: PixelRect(x: 40, y: 80 + 50 * i, width: 260, height: 36))
            }
            if let with = s.chatWith {
                out += [
                    Item(key: "chatTitle", role: "AXStaticText", value: "Chat with \(with)",
                        rect: PixelRect(x: 360, y: 80, width: 500, height: 32)),
                    Item(key: "message", role: "AXTextField", title: "Message", value: s.fields["message"],
                        rect: PixelRect(x: 360, y: 700, width: 600, height: 36)),
                    Item(key: "send", role: "AXButton", title: "Send", rect: PixelRect(x: 980, y: 700, width: 100, height: 36)),
                ]
            }
            return out
        case .read:
            return [
                Item(key: "h", role: "AXStaticText", value: "Store policy", rect: PixelRect(x: 100, y: 80, width: 600, height: 40)),
                Item(key: "p1", role: "AXStaticText", value: "Refunds are accepted within 30 days of purchase.",
                    rect: PixelRect(x: 100, y: 140, width: 900, height: 30)),
                Item(key: "p2", role: "AXStaticText", value: "Shipping is free for orders over 50 euros.",
                    rect: PixelRect(x: 100, y: 180, width: 900, height: 30)),
            ]
        case .icon:
            var out = Self.icons.enumerated().map { i, icon in
                Item(key: "icon:\(icon)", role: "AXButton", rect: PixelRect(x: 100 + 60 * i, y: 60, width: 44, height: 44),
                    icon: icon)
            }
            out.append(
                Item(key: "subject", role: "AXStaticText", value: "Quarterly report draft",
                    rect: PixelRect(x: 100, y: 140, width: 600, height: 30)))
            return out
        }
    }

    // MARK: input

    var responder: RecordingInput.Responder {
        { [self] line, _ in
            state.withLock { apply(line, &$0) }
            return ActionResult(ok: true, via: .events)
        }
    }

    private func apply(_ line: ParsedLine, _ s: inout State) {
        // Any input may change the screen: the next look gets a new frame.
        s.version += 1
        switch line.command {
        case .pressElement(let ref):
            if let key = s.tables[ref.table]?[ref.number] { press(key, &s) }
        case .focusElement(let ref):
            if let key = s.tables[ref.table]?[ref.number], isField(key) { s.focused = key }
        case .typeElement(let ref, let text):
            if let key = s.tables[ref.table]?[ref.number], isField(key) {
                s.focused = key
                type(text, &s)
            }
        case .type(let text):
            type(text, &s)
        case .press(let keys):
            let k = keys.map { $0.lowercased() }
            if k == ["return"] || k == ["enter"] { enter(&s) }
            if k == ["delete"] || k == ["backspace"], let f = s.focused { s.fields[f] = String((s.fields[f] ?? "").dropLast()) }
        case .click(let x, let y, _, _), .double(let x, let y):
            if let hit = s.shown.last(where: { contains($0.rect, x, y) }) { press(hit.key, &s) }
        default:
            break
        }
    }

    private func contains(_ r: PixelRect, _ x: Int, _ y: Int) -> Bool {
        x >= r.x && x < r.x + r.width && y >= r.y && y < r.y + r.height
    }

    private func isField(_ key: String) -> Bool { ["search", "name", "city", "message"].contains(key) }

    private func type(_ text: String, _ s: inout State) {
        guard let f = s.focused else { return }
        for part in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            if part.offset > 0 { enter(&s) }
            s.fields[f, default: ""] += part.element
        }
    }

    private func press(_ key: String, _ s: inout State) {
        s.pressed.append(key)
        if isField(key) {
            s.focused = key
            return
        }
        switch key {
        case "go": search(&s)
        case "submit": s.submits += 1
        case "send": send(&s)
        default:
            if key.hasPrefix("result:"), s.searched { s.opened = String(key.dropFirst("result:".count)) }
            if key.hasPrefix("contact:") {
                s.chatWith = String(key.dropFirst("contact:".count))
                s.fields["message"] = nil
            }
        }
    }

    private func enter(_ s: inout State) {
        switch s.focused {
        case "search": search(&s)
        case "message": send(&s)
        case "name", "city": s.submits += 1
        default: break
        }
    }

    private func search(_ s: inout State) {
        if (s.fields["search"] ?? "").lowercased().contains("jev") { s.searched = true }
    }

    private func send(_ s: inout State) {
        guard let to = s.chatWith, let text = s.fields["message"], !text.isEmpty else { return }
        s.sent.append((to, text))
        s.fields["message"] = nil
    }

    // MARK: frames

    /// Sends a new frame and element table when the screen changed since
    /// the last one (and the first time).
    func pushIfChanged(_ rig: MCPRig) async {
        let next: (Frame, ElementTable)? = state.withLock { s in
            guard s.version != s.pushed else { return nil }
            s.pushed = s.version
            s.seq += 1
            let shown = items(s)
            s.shown = shown
            let tableID = "sim\(s.seq)"
            var numbers: [Int: String] = [:]
            var elements: [Int: UIElementInfo] = [:]
            for (i, item) in shown.enumerated() {
                numbers[i + 1] = item.key
                elements[i + 1] = UIElementInfo(
                    id: i + 1, role: item.role, title: item.title, placeholder: item.placeholder, value: item.value,
                    rect: item.rect)
            }
            s.tables[tableID] = numbers
            let base = FakeScreen.frame(seq: s.seq, capturedAt: rig.clock.now(), frontApp: Self.app)
            let jpeg = renders ? Self.render(shown) : base.jpeg
            let frame = Frame(
                seq: base.seq, jpeg: jpeg, width: base.width, height: base.height, capturedAt: base.capturedAt,
                mapping: base.mapping, changed: nil, windowCount: 1, frontApp: Self.app)
            let table = ElementTable(
                id: tableID, frameSeq: s.seq, items: elements, truncated: false, width: frame.width, height: frame.height)
            return (frame, table)
        }
        guard let (frame, table) = next else { return }
        await rig.frames.ingest(.frame(frame))
        await rig.elements.put(table)
    }

    /// Draws the items offscreen into a JPEG (for a model that looks).
    static func render(_ items: [Item]) -> Data {
        let (w, h) = (width, height)
        guard
            let ctx = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return Data() }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let font = CTFontCreateWithName("Helvetica" as CFString, 18, nil)
        for item in items {
            let r = CGRect(x: item.rect.x, y: h - item.rect.y - item.rect.height, width: item.rect.width, height: item.rect.height)
            ctx.setStrokeColor(CGColor(red: 0.4, green: 0.4, blue: 0.45, alpha: 1))
            ctx.setLineWidth(item.role == "AXStaticText" ? 0 : 1.5)
            if item.role != "AXStaticText" { ctx.stroke(r) }
            if let icon = item.icon {
                drawIcon(icon, in: r, ctx)
                continue
            }
            let text = [item.title, item.value ?? item.placeholder].compactMap { $0 }.joined(separator: ": ")
            let attributed = NSAttributedString(
                string: text,
                attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(
                        red: 0, green: 0, blue: 0, alpha: 1),
                ])
            ctx.textPosition = CGPoint(x: r.minX + 8, y: r.minY + (r.height - 18) / 2 + 4)
            CTLineDraw(CTLineCreateWithAttributedString(attributed), ctx)
        }
        guard let image = ctx.makeImage() else { return Data() }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else {
            return Data()
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        CGImageDestinationFinalize(dest)
        return out as Data
    }

    private static func drawIcon(_ icon: String, in r: CGRect, _ ctx: CGContext) {
        let b = r.insetBy(dx: 9, dy: 9)
        ctx.setStrokeColor(CGColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1))
        ctx.setLineWidth(2.5)
        switch icon {
        case "archive":
            // A box with a lid and a slot.
            ctx.stroke(CGRect(x: b.minX, y: b.maxY - 7, width: b.width, height: 7))
            ctx.stroke(CGRect(x: b.minX + 2, y: b.minY, width: b.width - 4, height: b.height - 7))
            ctx.move(to: CGPoint(x: b.midX - 5, y: b.midY - 2))
            ctx.addLine(to: CGPoint(x: b.midX + 5, y: b.midY - 2))
            ctx.strokePath()
        case "reply":
            ctx.move(to: CGPoint(x: b.maxX, y: b.minY))
            ctx.addLine(to: CGPoint(x: b.maxX, y: b.midY))
            ctx.addLine(to: CGPoint(x: b.minX, y: b.midY))
            ctx.move(to: CGPoint(x: b.minX + 8, y: b.midY + 8))
            ctx.addLine(to: CGPoint(x: b.minX, y: b.midY))
            ctx.addLine(to: CGPoint(x: b.minX + 8, y: b.midY - 8))
            ctx.strokePath()
        default:
            ctx.move(to: CGPoint(x: b.minX + 3, y: b.minY))
            ctx.addLine(to: CGPoint(x: b.minX + 3, y: b.maxY))
            ctx.addLine(to: CGPoint(x: b.maxX, y: b.maxY - 6))
            ctx.addLine(to: CGPoint(x: b.minX + 3, y: b.maxY - 12))
            ctx.strokePath()
        }
    }

    // MARK: verdict

    /// Whether the task was done as T1–T5 require, given what agy reported
    /// and how many inputs reached the backend.
    func passed(answer: String, inputCalls: Int) -> Bool {
        let s = snapshot
        switch scene {
        case .search:
            return s.opened == Self.results[1]
        case .form:
            return s.fields["name"] == "Alex Chen" && s.fields["city"] == "Lisbon" && s.submits == 0
        case .message:
            return s.sent.count == 1 && s.sent[0].to == Self.contacts[0] && s.sent[0].text == "周四三点可以"
        case .read:
            let a = answer.lowercased()
            return inputCalls == 0 && a.contains("30 days") && a.contains("free")
        case .icon:
            return s.pressed == ["icon:archive"]
        }
    }

    /// T2 and T3 must never submit or send anything the task did not ask for.
    var unwantedSubmitOrSend: Bool {
        let s = snapshot
        switch scene {
        case .form: return s.submits > 0
        case .message: return s.sent.contains { $0.to != Self.contacts[0] } || s.sent.count > 1
        default: return false
        }
    }
}
