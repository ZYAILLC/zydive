import SwiftUI

/// Text styles: the system font (SF Pro; PingFang SC for Chinese) at the
/// point sizes of the window and island layouts. Layouts using them must let
/// text grow (no fixed text heights), so one step larger still fits.
enum ZyFont {
    // Windows
    /// Window heading, such as "General" in settings.
    static let pageTitle = sized(21, .bold)
    /// Section heading inside a page.
    static let sectionTitle = sized(15, .bold)
    static let body = sized(14, .regular)
    /// Row titles and selected navigation items.
    static let bodyEmphasized = sized(14, .semibold)
    /// Row descriptions and notes under a heading.
    static let caption = sized(13, .regular)
    static let button = sized(13, .semibold)
    static let popUp = sized(13, .medium)
    static let chip = sized(12, .semibold)

    // Island
    static let islandTitle = sized(15, .semibold)
    static let islandDetail = sized(13, .regular)
    static let islandButton = sized(13, .semibold)
    /// Step counter and elapsed time ("2/4", "0:11").
    static let islandCounter = Font.system(size: 12, weight: .semibold, design: .monospaced)

    private static func sized(_ size: CGFloat, _ weight: Font.Weight) -> Font {
        Font.system(size: size, weight: weight)
    }
}

/// Fixed sizes from the layouts.
enum ZyMetrics {
    // Windows
    static let buttonHeight: CGFloat = 34
    static let buttonCornerRadius: CGFloat = 9
    static let buttonPadding: CGFloat = 14
    static let segmentHeight: CGFloat = 28
    static let segmentCornerRadius: CGFloat = 7
    static let segmentTrackCornerRadius: CGFloat = 10
    static let chipCornerRadius: CGFloat = 10
    static let switchSize = CGSize(width: 42, height: 26)
    static let switchKnob: CGFloat = 20
    static let rowVerticalPadding: CGFloat = 12
    static let windowCornerRadius: CGFloat = 14

    static let settingsMinimumSize = CGSize(width: 1040, height: 700)
    static let settingsSidebarWidth: CGFloat = 212
    static let onboardingSize = CGSize(width: 640, height: 560)
    static let historySize = CGSize(width: 1200, height: 740)

    // Island
    static let islandButtonHeight: CGFloat = 40
    static let islandButtonCornerRadius: CGFloat = 11
    static let islandStopHeight: CGFloat = 30
    static let islandHorizontalPadding: CGFloat = 16
    /// Bottom corners of the island under the notch.
    static let islandCornerRadius: CGFloat = 26
    /// The free-floating capsule on screens without a notch.
    static let capsuleCornerRadius: CGFloat = 22
    static let capsuleTopInset: CGFloat = 12
    /// One light-in-the-fold cycle while working.
    static let markPulsePeriod: Double = 1.1
}

/// Island width for each kind of content.
enum IslandWidth: CGFloat, CaseIterable, Sendable {
    /// Idle, and working while collapsed.
    case compact = 290
    case input = 480
    case listening = 520
    /// Working, asking to confirm, done.
    case working = 470
    /// Taken over, error, dry run.
    case notice = 400
    /// Question, live conversation.
    case question = 420
    case guide = 500
    /// Capsule on a screen without a notch.
    case capsule = 360
}
