// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// Why an element list was refused as a whole.
public enum ElementTableError: Error, Equatable, Sendable, CustomStringConvertible {
    case invalidID
    case invalidFrameSeq
    case invalidFrameSize
    case invalidList
    case invalidElement

    public var description: String {
        switch self {
        case .invalidID: "invalid element table id"
        case .invalidFrameSeq: "invalid element table frame_seq"
        case .invalidFrameSize: "invalid element table frame size"
        case .invalidList: "invalid or oversized element list"
        case .invalidElement: "invalid element"
        }
    }
}

/// Validation of an element list before any of it reaches a model, as
/// Freefall's `elements.parse_table` does it:
///
/// - Elements whose centre is outside the frame are dropped: the model gets
///   nothing the screenshot does not show.
/// - Text is one line of printable characters, at most 200; format
///   characters (zero-width spaces and joiners, soft hyphens, direction
///   marks) are removed rather than spaced, so "Se\u{200B}nd" reads as Send
///   for the safety rules.
/// - At most 150 elements are kept, in the reader's order.
public enum ElementTableBuilder {
    /// What the prompt may carry; the reader lists at most this many.
    public static let maxElements = 150
    /// A list longer than this is refused outright.
    public static let maxListed = 300
    /// Longest text kept per field.
    public static let maxText = 200
    static let maxRole = 64
    static let maxIDLength = 64

    /// The text fields read, by their wire names (`id` is the identifier).
    static let textKeys = ["title", "label", "placeholder", "id", "value", "help", "ancestor", "dialog"]

    // MARK: typed input

    /// A table from elements the reader numbered (`UIElementInfo.id` is the
    /// `#N`). `truncated`: the reader stopped before the end of the tree.
    public static func build(
        id: String, frameSeq: UInt32, width: Int, height: Int, elements: [UIElementInfo], truncated: Bool = false
    ) throws(ElementTableError) -> ElementTable {
        let raw = elements.map { e in
            RawElement(
                n: int32(e.id), role: e.role, subrole: e.subrole,
                box: [int32(e.rect.x), int32(e.rect.y), int32(e.rect.width), int32(e.rect.height)],
                texts: [
                    "title": e.title, "label": e.label, "placeholder": e.placeholder, "id": e.identifier,
                    "value": e.value, "help": e.help, "ancestor": e.ancestor, "dialog": e.dialog,
                ].compactMapValues { $0 },
                disabled: !e.enabled, layer: e.layer)
        }
        return try validate(
            id: id, frameSeq: int32(Int(frameSeq)), frame: [int32(width), int32(height)], elements: raw,
            truncated: truncated)
    }

    // MARK: JSON-shaped input

    /// A table from a JSON object (as `JSONSerialization` returns it) with the
    /// keys `table`, `frame_seq`, `frame` ([width, height]), `elements` and
    /// `truncated`; each element has `n`, `role`, `x`, `y`, `w`, `h`, the
    /// text fields, `enabled` and `layer`. Values of the wrong type count as
    /// missing, exactly as Freefall's reference reads them.
    public static func parse(_ payload: [String: Any]) throws(ElementTableError) -> ElementTable {
        let frame: [Int?]? = (payload["frame"] as? [Any]).map { $0.map(Loose.int) }
        let list = payload["elements"] as? [Any]
        let raw: [RawElement?]? = list.map { items in
            items.map { item -> RawElement? in
                guard let e = item as? [String: Any] else { return nil }
                return RawElement(
                    n: Loose.int(e["n"]), role: e["role"] as? String, subrole: nil,
                    box: ["x", "y", "w", "h"].map { Loose.int(e[$0]) },
                    texts: Dictionary(uniqueKeysWithValues: textKeys.compactMap { k in (e[k] as? String).map { (k, $0) } }),
                    disabled: Loose.isFalse(e["enabled"]), layer: (e["layer"] as? String).flatMap(Layer.init(rawValue:)))
            }
        }
        return try validate(
            id: payload["table"] as? String, frameSeq: Loose.int(payload["frame_seq"]), frame: frame, elements: raw,
            truncated: Loose.isTrue(payload["truncated"]))
    }

    // MARK: rules

    struct RawElement {
        var n: Int?
        var role: String?
        var subrole: String?
        /// x, y, w, h; nil where missing or out of range.
        var box: [Int?]
        var texts: [String: String]
        var disabled: Bool
        var layer: Layer?
    }

    /// `elements`: nil when not a list; an element is nil when it is not an object.
    static func validate(
        id: String?, frameSeq: Int?, frame: [Int?]?, elements: [RawElement?]?, truncated: Bool
    ) throws(ElementTableError) -> ElementTable {
        guard let id, case let s = id.unicodeScalars, !s.isEmpty, s.count <= maxIDLength, Py.isPrintable(s) else {
            throw .invalidID
        }
        guard let frameSeq, frameSeq >= 0 else { throw .invalidFrameSeq }
        guard let frame, frame.count == 2, let w = frame[0], let h = frame[1], w > 0, h > 0 else {
            throw .invalidFrameSize
        }
        guard let elements, elements.count <= maxListed else { throw .invalidList }
        var items: [Int: UIElementInfo] = [:]
        var order: [Int] = []
        for raw in elements {
            guard let e = raw else { throw .invalidElement }
            let role = e.role.flatMap(cleanText)
            guard let n = e.n, n >= 1, let role, let x = e.box[0], let y = e.box[1], let ew = e.box[2],
                let eh = e.box[3], items[n] == nil
            else { throw .invalidElement }
            let cx = x + floorHalf(ew), cy = y + floorHalf(eh)
            if ew <= 0 || eh <= 0 || !(0 <= cx && cx < w && 0 <= cy && cy < h) {
                continue  // not on the frame: the model cannot see it, so it does not get it
            }
            let text = { (k: String) in e.texts[k].flatMap(cleanText) }
            items[n] = UIElementInfo(
                id: n, role: String(String.UnicodeScalarView(role.unicodeScalars.prefix(maxRole))),
                subrole: e.subrole.flatMap(cleanText), title: text("title"), label: text("label"),
                placeholder: text("placeholder"), help: text("help"), identifier: text("id"), value: text("value"),
                ancestor: text("ancestor"), dialog: text("dialog"), layer: e.layer,
                rect: PixelRect(x: x, y: y, width: ew, height: eh), enabled: !e.disabled)
            order.append(n)
            if items.count >= maxElements { break }
        }
        let capped = items.count >= maxElements && elements.count > items.count
        return ElementTable(
            id: id, frameSeq: UInt32(frameSeq), items: items, truncated: truncated || capped, width: w, height: h,
            order: order)
    }

    /// One line of printable text, at most `maxText` characters (Unicode
    /// scalars); nil when nothing is left.
    public static func cleanText(_ text: String) -> String? {
        var v = text.scalars
        if !Py.isPrintable(v) {
            v = v.compactMap { c in Py.isPrintable(c) ? c : (Py.isFormat(c) ? nil : " ") }
        }
        let out = Py.squash(v).prefix(maxText)
        return out.isEmpty ? nil : out.string
    }

    /// `n // 2` with Python's floor division.
    static func floorHalf(_ n: Int) -> Int { n >= 0 ? n / 2 : -((-n + 1) / 2) }

    /// An integer the wire accepts: a signed 32-bit value.
    static func int32(_ v: Int) -> Int? { v >= -2_147_483_648 && v <= 2_147_483_647 ? v : nil }

    /// Python's type tests on JSON values: an integer is never a boolean or a
    /// float, `is False` / `is True` only match booleans.
    enum Loose {
        static func number(_ v: Any?) -> NSNumber? { v as? NSNumber }

        static func isBool(_ n: NSNumber) -> Bool { CFGetTypeID(n) == CFBooleanGetTypeID() }

        static func int(_ v: Any?) -> Int? {
            guard let n = number(v), !isBool(n), !CFNumberIsFloatType(n) else { return nil }
            let d = n.doubleValue
            guard d >= -2_147_483_648, d <= 2_147_483_647 else { return nil }
            let i = n.intValue
            return Double(i) == d ? i : nil
        }

        static func isFalse(_ v: Any?) -> Bool {
            guard let n = number(v), isBool(n) else { return false }
            return !n.boolValue
        }

        static func isTrue(_ v: Any?) -> Bool {
            guard let n = number(v), isBool(n) else { return false }
            return n.boolValue
        }

        /// A JSON number (booleans count as 0 and 1, as in Python) equal to `value`.
        static func equals(_ v: Any?, _ value: Int) -> Bool {
            guard let n = number(v) else { return false }
            return n.doubleValue == Double(value)
        }
    }
}
