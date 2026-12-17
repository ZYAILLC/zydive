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
}

/// The elements read for one frame. `#N` commands are only valid against the
/// table of the frame they were planned on.
public struct ElementTable: Sendable {
    public let id: String
    public let frameSeq: UInt32
    public let items: [Int: UIElementInfo]
    /// True when the app had more elements than were read.
    public let truncated: Bool

    public init(id: String, frameSeq: UInt32, items: [Int: UIElementInfo], truncated: Bool) {
        self.id = id
        self.frameSeq = frameSeq
        self.items = items
        self.truncated = truncated
    }

    public subscript(_ number: Int) -> UIElementInfo? { items[number] }
}
