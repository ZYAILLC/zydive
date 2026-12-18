import AppKit
import SwiftUI

/// An sRGB colour written as `0xRRGGBB`, the way the colour tables are written.
struct RGB: Hashable, Sendable {
    let hex: UInt32

    init(_ hex: UInt32) { self.hex = hex }

    var red: Double { Double((hex >> 16) & 0xFF) / 255 }
    var green: Double { Double((hex >> 8) & 0xFF) / 255 }
    var blue: Double { Double(hex & 0xFF) / 255 }

    var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
    var color: Color { Color(.sRGB, red: red, green: green, blue: blue) }
}

/// Colours of the floating island. The island is always dark, in light and
/// dark appearance alike, so these do not adapt.
enum IslandColors {
    static let background = RGB(0x0A0D12).color
    /// Inner cards, such as the confirmation card.
    static let card = RGB(0x1B2029).color
    /// Neutral two-up buttons ("End task", answer options).
    static let neutralButton = RGB(0x2C333E).color
    static let primaryButton = RGB(0x1F66E5).color

    static let text = RGB(0xF4F6F9).color
    static let secondaryText = RGB(0xB4BDC9).color
    static let tertiaryText = RGB(0xA3ADBA).color

    /// Accent for progress and live waveforms; `titleBlue` for headings.
    static let accent = RGB(0x6EA8FF).color
    static let titleBlue = RGB(0x8DBBFF).color

    /// Waiting for the user: asking, taking over, cannot confirm, paused capture.
    static let waiting = RGB(0xFFB938).color
    static let waitingTitle = RGB(0xFFC861).color

    static let stop = RGB(0xFF6B5E).color
    static let stopButton = RGB(0x3A1D1C).color
    static let stopButtonText = RGB(0xFF9A90).color

    static let done = RGB(0x4CD08A).color
    static let doneTitle = RGB(0x6FDDA3).color

    /// Keyboard focus ring.
    static let focus = RGB(0x6EA8FF).color
    /// Border added when "Increase contrast" is on.
    static let contrastBorder = RGB(0xF4F6F9).color.opacity(0.6)
}

/// Colours of the windows (settings, onboarding, history). Each follows the
/// system light or dark appearance.
enum SurfaceColors {
    static let background = adaptive(light: 0xFFFFFF, dark: 0x171B22)
    /// Settings sidebar and segmented control track.
    static let sidebar = adaptive(light: 0xF1F4F8, dark: 0x11151B)
    static let card = adaptive(light: 0xFFFFFF, dark: 0x1D222B)
    static let line = adaptive(light: 0xDDE3EA, dark: 0x323A46)
    static let ink = adaptive(light: 0x10161F, dark: 0xF1F4F8)
    static let secondaryInk = adaptive(light: 0x566170, dark: 0xA9B3BF)
    static let accent = adaptive(light: 0x1F66E5, dark: 0x2A6FEA)
    /// Selected navigation item and soft chips.
    static let soft = adaptive(light: 0xE6EEFC, dark: 0x1B3158)
    static let softInk = adaptive(light: 0x174FB5, dark: 0xA9CBFF)
    static let ok = adaptive(light: 0x17603D, dark: 0x8BE5B5)
    static let okBackground = adaptive(light: 0xDDF3E7, dark: 0x163626)
    static let warn = adaptive(light: 0x7A4E00, dark: 0xFFCF75)
    static let warnBackground = adaptive(light: 0xFDF0D2, dark: 0x3A2C10)
    /// Text fields, plain buttons and pop-up buttons.
    static let field = adaptive(light: 0xF7F9FB, dark: 0x11151B)
    /// A switch that is off.
    static let off = adaptive(light: 0xA9B3BF, dark: 0x566170)
    /// Text on accent-coloured controls.
    static let onAccent = RGB(0xFFFFFF).color

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        let lightColor = RGB(light).nsColor
        let darkColor = RGB(dark).nsColor
        return Color(
            nsColor: NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? darkColor : lightColor
            })
    }
}
