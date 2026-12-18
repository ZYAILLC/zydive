import AppCore
import AppKit
import SwiftUI

/// Names of the logo images in Assets.xcassets.
enum LogoImage: String, CaseIterable {
    /// The mark for 60 pt and up, with light and dark artwork.
    case mark = "Mark"
    /// The name drawn as outlines, with light and dark artwork.
    case wordmark = "Wordmark"
    /// The island mark without the light in the fold.
    case islandWings = "IslandMarkWings"
    /// The light in the fold of the island mark, drawn over the wings.
    case islandLight = "IslandMarkLight"
    /// Single-colour menu bar template, with the fold left open.
    case menuBar = "MenuBarIcon"

    var image: Image { Image(rawValue) }
}

/// The logo mark on a window (About, onboarding). 60 pt and up.
struct LogoMark: View {
    var size: CGFloat = 64

    var body: some View {
        LogoImage.mark.image
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .accessibilityLabel(Text(verbatim: Brand.appName))
    }
}

/// The name as drawn outlines, independent of installed fonts.
struct Wordmark: View {
    var height: CGFloat = 24
    /// Width / height of the artwork.
    static let aspectRatio: CGFloat = 329.0 / 96.0

    var body: some View {
        LogoImage.wordmark.image
            .resizable()
            .interpolation(.high)
            .frame(width: height * Self.aspectRatio, height: height)
            .accessibilityLabel(Text(verbatim: Brand.appName))
    }
}

/// The mark on the island. While `working`, only the light in the fold
/// fades in and out, one cycle per 1.1 s; with Reduce Motion it stays lit.
struct IslandMark: View {
    var size: CGFloat = 16
    var working = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            LogoImage.islandWings.image.resizable().interpolation(.high)
            light
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var light: some View {
        let image = LogoImage.islandLight.image.resizable().interpolation(.high)
        if working && !reduceMotion {
            image.phaseAnimator(IslandMarkPulse.phases) { content, opacity in
                content.opacity(opacity)
            } animation: { _ in
                .easeInOut(duration: IslandMarkPulse.halfPeriod)
            }
        } else {
            image
        }
    }
}

/// Timing of the working pulse: dim, then lit, each half a period.
enum IslandMarkPulse {
    static let phases: [Double] = [0.3, 1.0]
    static let halfPeriod = ZyMetrics.markPulsePeriod / 2
}

/// The menu bar image: a template, so macOS tints it for the menu bar.
enum MenuBarImage {
    static let pointSize: CGFloat = 18

    @MainActor static func make(accessibilityDescription: String) -> NSImage? {
        guard let image = NSImage(named: LogoImage.menuBar.rawValue)?.copy() as? NSImage else {
            return nil
        }
        image.size = NSSize(width: pointSize, height: pointSize)
        image.isTemplate = true
        image.accessibilityDescription = accessibilityDescription
        return image
    }
}
