// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// How element tables read in a prompt, as Freefall's `ElementTable.lines`
/// and `state_text` write them. Element names and values are app text: the
/// prompt marks them untrusted.
extension ElementTable {
    /// Longest name or value shown in a prompt line.
    static let promptValueChars = 60

    /// `button` for `AXButton`, `textfield` for `AXTextField`; `element` when
    /// the role is empty.
    public static func roleName(_ role: String) -> String {
        let r = role.scalars
        let bare = r.count >= 2 && r[0] == "A" && r[1] == "X" ? Array(r[2...]) : r
        let lowered = Py.lower(bare)
        return lowered.isEmpty ? "element" : lowered.string
    }

    /// Compact prompt lines: `#2 button "Search" @734,144`.
    ///
    /// The point is the element's centre in the coordinates the model writes
    /// (pixels or the 0-1000 grid), so it can match numbers to the image.
    /// Disabled elements say so, and elements in an open menu, popover, sheet
    /// or dialog say which.
    public func lines(space: CoordinateSpace = .pixels, limit: Int = ElementTableBuilder.maxElements) -> [String] {
        ordered.prefix(max(0, limit)).map { el in
            var cx = el.rect.x + ElementTableBuilder.floorHalf(el.rect.width)
            var cy = el.rect.y + ElementTableBuilder.floorHalf(el.rect.height)
            if space == .norm1000 {
                cx = Py.round(Double(cx * 1000) / Double(Swift.max(1, width)))
                cy = Py.round(Double(cy * 1000) / Double(Swift.max(1, height)))
            }
            let name = LineGrammar.elementName(el)
            var line = "#\(el.id) ".scalars + Self.roleName(el.role).scalars
            if !name.isEmpty { line += [" "] + LineGrammar.quote(Array(name.prefix(Self.promptValueChars))) }
            if let value = el.value?.scalars, !value.isEmpty, value != name {
                line += " = ".scalars + LineGrammar.quote(Array(value.prefix(Self.promptValueChars)))
            }
            if !el.enabled { line += " (disabled)".scalars }
            if let layer = el.layer { line += " (in open \(layer.rawValue))".scalars }
            return line.string + " @\(cx),\(cy)"
        }
    }

    /// Names and values on one line, for a question about the app's state
    /// (`textfield "To" = "Jev"; button "Send"`). Elements with neither are
    /// left out.
    public func stateText(limit: Int = 40) -> String {
        var parts: [String] = []
        for el in ordered.prefix(max(0, limit)) {
            let name = LineGrammar.elementName(el)
            let value = el.value?.scalars ?? []
            if name.isEmpty && value.isEmpty { continue }
            let role = Self.roleName(el.role).scalars
            var s = name.isEmpty ? role : role + [" "] + LineGrammar.quote(Array(name.prefix(40)))
            if !value.isEmpty, value != name {
                s += " = ".scalars + LineGrammar.quote(Array(value.prefix(Self.promptValueChars)))
            }
            parts.append(s.string)
        }
        return parts.joined(separator: "; ")
    }
}
