// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// Where an element sits in the UI stack. Used by the safety rules (a button
/// inside a dialog is judged together with the dialog text).
public enum Layer: String, Hashable, Sendable, Codable {
    case menu, popover, sheet, dialog
}

/// One accessibility element of the target app, as listed to the model as `#N`.
/// Secure (password) fields are never listed.
public struct UIElementInfo: Hashable, Sendable, Codable {
    /// The `#N` shown in the element table.
    public let id: Int
    public let role: String
    public let subrole: String?
    public let title: String?
    public let label: String?
    public let placeholder: String?
    public let help: String?
    public let identifier: String?
    public let value: String?
    /// Closest named ancestor, for elements without a name of their own.
    public let ancestor: String?
    /// Title and text of the dialog the element is in.
    public let dialog: String?
    public let layer: Layer?
    public let rect: PixelRect
    public let enabled: Bool

    public init(
        id: Int, role: String, subrole: String? = nil, title: String? = nil, label: String? = nil,
        placeholder: String? = nil, help: String? = nil, identifier: String? = nil, value: String? = nil,
        ancestor: String? = nil, dialog: String? = nil, layer: Layer? = nil, rect: PixelRect, enabled: Bool = true
    ) {
        self.id = id
        self.role = role
        self.subrole = subrole
        self.title = title
        self.label = label
        self.placeholder = placeholder
        self.help = help
        self.identifier = identifier
        self.value = value
        self.ancestor = ancestor
        self.dialog = dialog
        self.layer = layer
        self.rect = rect
        self.enabled = enabled
    }

    /// Every name the element carries, in the order the safety rules read them.
    public var names: [String] {
        [title, label, placeholder, help, identifier].compactMap { name in
            guard let name, !name.isEmpty else { return nil }
            return name
        }
    }

    /// The same element under another table number and enabled state.
    public func numbered(_ number: Int, enabled: Bool) -> UIElementInfo {
        UIElementInfo(
            id: number, role: role, subrole: subrole, title: title, label: label, placeholder: placeholder,
            help: help, identifier: identifier, value: value, ancestor: ancestor, dialog: dialog, layer: layer,
            rect: rect, enabled: enabled)
    }
}

/// The elements read for one frame. `#N` commands are only valid against the
/// table of the frame they were planned on.
public struct ElementTable: Sendable {
    public let id: String
    public let frameSeq: UInt32
    public let items: [Int: UIElementInfo]
    /// True when the app had more elements than were read.
    public let truncated: Bool
    /// Size in pixels of the frame the rectangles are in; 0 when unknown.
    public let width: Int
    public let height: Int
    /// The element numbers in listing order (open menus and dialogs and
    /// actionable elements first, as the reader numbered them).
    public let order: [Int]

    /// `order` defaults to the numbers in ascending order; numbers that are
    /// not in `items` are dropped from it.
    public init(
        id: String, frameSeq: UInt32, items: [Int: UIElementInfo], truncated: Bool, width: Int = 0, height: Int = 0,
        order: [Int]? = nil
    ) {
        self.id = id
        self.frameSeq = frameSeq
        self.items = items
        self.truncated = truncated
        self.width = width
        self.height = height
        if let order {
            var seen = Set<Int>()
            let listed = order.filter { items[$0] != nil && seen.insert($0).inserted }
            self.order = listed + items.keys.filter { !seen.contains($0) }.sorted()
        } else {
            self.order = items.keys.sorted()
        }
    }

    public subscript(_ number: Int) -> UIElementInfo? { items[number] }

    /// Number of elements listed.
    public var count: Int { items.count }

    /// The elements in listing order.
    public var ordered: [UIElementInfo] { order.compactMap { items[$0] } }

    /// True when the rectangles are in a frame of this size.
    public func fits(width: Int, height: Int) -> Bool { self.width == width && self.height == height }

    /// The same table, valid for a newer frame (`frameSeq` never goes back).
    func advanced(to seq: UInt32) -> ElementTable {
        guard seq > frameSeq else { return self }
        return ElementTable(
            id: id, frameSeq: seq, items: items, truncated: truncated, width: width, height: height, order: order)
    }
}
