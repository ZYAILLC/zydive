import AppCore
import AppKit
import SwiftUI

/// Onboarding text lookups that are not a plain `l10n("key")`.
@MainActor
enum OnboardingText {
    /// What went wrong while connecting, and what to do. `server` names the
    /// local server for `.notRunning`.
    static func failure(_ failure: ConnectFailure, server: String = "", _ l10n: L10n) -> String {
        switch failure {
        case .cancelled: l10n("onboarding.failure.cancelled")
        case .timedOut: l10n("onboarding.failure.timedOut")
        case .planUsageNotEnabled: l10n("onboarding.failure.planUsageNotEnabled")
        case .badKey: l10n("onboarding.failure.badKey")
        case .noCredit: l10n("onboarding.failure.noCredit")
        case .regionUnsupported: l10n("onboarding.failure.regionUnsupported")
        case .network: l10n("onboarding.failure.network")
        case .notRunning: l10n("onboarding.failure.notRunning", server)
        case .noModels: l10n("onboarding.failure.noModels")
        case .keychain: l10n("onboarding.failure.keychain")
        case .other: l10n("onboarding.failure.other")
        }
    }

    static func title(_ step: OnboardingStep, _ l10n: L10n) -> String {
        switch step {
        case .chooseAI: l10n("onboarding.choose.title")
        case .whatIsSent: l10n("onboarding.sent.title")
        case .permissions: l10n("onboarding.permissions.title")
        case .tryIt: l10n("onboarding.try.title")
        }
    }

    static func permissionTitle(_ kind: PermissionKind, _ l10n: L10n) -> String {
        switch kind {
        case .screenRecording: l10n("onboarding.permissions.screen")
        case .accessibility: l10n("onboarding.permissions.accessibility")
        case .inputMonitoring: l10n("onboarding.permissions.inputMonitoring")
        case .microphone: l10n("onboarding.permissions.microphone")
        }
    }

    static func permissionDetail(_ kind: PermissionKind, _ l10n: L10n) -> String {
        switch kind {
        case .screenRecording: l10n("onboarding.permissions.screen.detail")
        case .accessibility: l10n("onboarding.permissions.accessibility.detail")
        case .inputMonitoring: l10n("onboarding.permissions.inputMonitoring.detail")
        case .microphone: l10n("onboarding.permissions.microphone.detail")
        }
    }

    /// A key vendor as the form lists it: "Qwen (China)".
    static func vendorName(_ vendor: KeyVendor, _ l10n: L10n) -> String {
        let name = vendor.name.name(for: l10n.language)
        switch vendor.region {
        case .china?: return l10n("onboarding.key.vendorWithRegion", name, l10n("onboarding.key.region.china"))
        case .international?:
            return l10n("onboarding.key.vendorWithRegion", name, l10n("onboarding.key.region.international"))
        case nil: return name
        }
    }

    /// The keys of a shortcut as keycaps: "⌃ Control", "Space".
    static func keycaps(_ shortcut: Shortcut, _ l10n: L10n) -> [String] {
        var caps = shortcut.modifiers.sorted().map { modifier -> String in
            switch modifier {
            case .control: l10n("onboarding.try.key.control")
            case .option: l10n("onboarding.try.key.option")
            case .shift: l10n("onboarding.try.key.shift")
            case .cmd: l10n("onboarding.try.key.command")
            }
        }
        switch shortcut.key {
        case .named("space"): caps.append(l10n("onboarding.try.key.space"))
        case .named("return"): caps.append(l10n("onboarding.try.key.return"))
        case .named(let other): caps.append(other.capitalized)
        case .character(let c): caps.append(c)
        case .code(let code): caps.append(String(code))
        }
        return caps
    }

    /// The three example sentences of the last step.
    static func examples(_ l10n: L10n) -> [String] {
        [l10n("onboarding.try.example1"), l10n("onboarding.try.example2"), l10n("onboarding.try.example3")]
    }

    /// The page the browser shows after Sign in with ChatGPT.
    static func callbackPage(_ l10n: L10n) -> (success: String, successBody: String, failure: String, failureBody: String) {
        (
            l10n("onboarding.chatgpt.page.successTitle"), l10n("onboarding.chatgpt.page.successBody", Brand.appName),
            l10n("onboarding.chatgpt.page.failureTitle"), l10n("onboarding.chatgpt.page.failureBody", Brand.appName)
        )
    }
}

/// Colours of the onboarding window beyond the shared window palette.
enum OnboardingInk {
    /// Background of the selected card.
    static let selectedCard = adaptive(light: 0xF3F7FE, dark: 0x18243A)
    /// Inactive step dots and keycap borders.
    static let dot = adaptive(light: 0xCBD4DE, dark: 0x3A4350)
    /// The panel shade over the window.
    static let shade = Color.black.opacity(0.28)
    /// Window shadow in the off-screen shots.
    static let shadow = Color(.sRGB, red: 3 / 255, green: 10 / 255, blue: 18 / 255, opacity: 0.4)
    /// The window buttons drawn in the off-screen shots (the real window
    /// has its own).
    static let windowDots = [RGB(0xFF6B5E).color, RGB(0xFFB938).color, RGB(0x4CD08A).color]

    static func adaptive(light: UInt32, dark: UInt32) -> Color {
        let lightColor = RGB(light).nsColor
        let darkColor = RGB(dark).nsColor
        return Color(
            nsColor: NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? darkColor : lightColor
            })
    }
}
