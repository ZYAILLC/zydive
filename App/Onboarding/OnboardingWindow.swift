import AppCore
import AppKit
import SwiftUI

/// The onboarding window: 640 × 560, not resizable, a transparent title
/// bar over the content. Closing it keeps the progress; the next launch
/// opens it where it stopped.
@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    let model: OnboardingModel
    let l10n: L10n
    private let window: NSWindow
    /// Called once the window is gone, with how onboarding ended.
    var onFinish: (OnboardingModel.Ending) -> Void = { _ in }
    private var closingFromModel = false

    init(model: OnboardingModel, l10n: L10n) {
        self.model = model
        self.l10n = l10n
        window = NSWindow(
            contentRect: CGRect(origin: .zero, size: ZyMetrics.onboardingSize),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: true)
        super.init()
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: OnboardingRootView(model: model, l10n: l10n))
        window.delegate = self
        window.center()
        model.onEnd = { [weak self] ending in self?.ended(ending) }
        updateTitle()
    }

    func show(at step: OnboardingStep) {
        model.start(at: step)
        // An accessory app has no Dock icon; while the window is open it
        // gets one, so the window can be found with ⌘Tab.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// The window title (read by VoiceOver and Mission Control), in the
    /// interface language.
    private func updateTitle() {
        withObservationTracking {
            window.title = l10n("onboarding.window.title", Brand.appName)
        } onChange: { [weak self] in
            Task { @MainActor in self?.updateTitle() }
        }
    }

    private func ended(_ ending: OnboardingModel.Ending) {
        if window.isVisible {
            closingFromModel = true
            window.close()
        }
        NSApp.setActivationPolicy(.accessory)
        onFinish(ending)
    }

    func windowWillClose(_ notification: Notification) {
        // The red button: keep everything for the next launch.
        if !closingFromModel { model.windowClosed() }
    }
}

/// Starts ZyDive again (Screen Recording may only apply to a new process).
/// The onboarding progress is saved, so the new process continues on the
/// permissions step.
@MainActor
func reopenApp() {
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.createsNewApplicationInstance = true
    let url = Bundle.main.bundleURL
    Task { @MainActor in
        _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        NSApp.terminate(nil)
    }
}
