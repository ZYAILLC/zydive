import AppCore
import AppKit
import MacBridge

/// Starts the app as an accessory: no Dock icon, the menu bar entry and the
/// floating island. Windows such as Settings and History switch the policy
/// to `.regular` while open and back to `.accessory` when the last one closes.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusMenu: StatusMenu?
    private var island: IslandController?
    private var onboarding: OnboardingWindowController?
    /// One registrar for every global shortcut of the app; each user gets
    /// its own channel (Carbon hands each hot key to a single handler).
    private let hotKeys = HotKeyHub(base: CarbonHotKeys())
    let model = AppModel(l10n: .shared)
    let settings = SettingsStore()
    lazy var onboardingProgress = OnboardingProgressStore(backend: UserDefaultsSettingsBackend())

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let firstRun = FirstRunDryRun(progress: onboardingProgress)
        model.adjustMode = { firstRun.mode(for: $0) }
        let island = IslandController(model: model, hotKeys: hotKeys.channel())
        island.start()
        self.island = island
        statusMenu = StatusMenu(l10n: .shared, model: model, openTextBox: { [weak island] in island?.takeKeyboard() })
        if case .show(let step) = OnboardingLaunch.decide(settings: settings.current, progress: onboardingProgress.current) {
            showOnboarding(at: step)
        }
    }

    /// Opens first-run onboarding at `step` (where it stopped last time).
    func showOnboarding(at step: OnboardingStep) {
        guard onboarding == nil else { return }
        let onboardingModel = OnboardingModel(
            settings: settings, store: onboardingProgress,
            connector: LiveOnboardingConnector(settings: settings, l10n: .shared), access: SystemPermissions(),
            listApps: { runningShareableApps() })
        onboardingModel.onReopen = { reopenApp() }
        let controller = OnboardingWindowController(model: onboardingModel, l10n: .shared)
        controller.onFinish = { [weak self] ending in
            self?.onboarding = nil
            // An example sentence runs at once; the first task is a dry run.
            if case .tryExample(let text) = ending { self?.model.start(text, mode: .dryRun) }
        }
        onboarding = controller
        controller.show(at: step)
    }

    func applicationWillTerminate(_ notification: Notification) {
        island?.stop()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
