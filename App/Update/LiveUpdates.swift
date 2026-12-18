// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import AppKit
import MacBridge

extension UpdateController {
    /// The app's controller: GitHub releases, the trusted keys, the app's
    /// own bundle, and a relaunch through `AppRelauncher` before quitting.
    convenience init(settings: SettingsModel, defaults: UserDefaults = .standard, bundle: Bundle = .main) {
        let version = (bundle.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap(UpdateVersion.init)
        let running = RunningApp(
            url: bundle.bundleURL, bundleID: bundle.bundleIdentifier ?? Brand.bundleID,
            version: version ?? UpdateVersion(major: 0, minor: 0, patch: 0))
        let updater = Updater(
            feed: .github, keys: UpdateKeys.decode(UpdateKeys.trusted), running: running,
            workFolder: DataDirectory.standard().url.appending(path: "Updates", directoryHint: .isDirectory),
            transport: URLSessionUpdateTransport(), verifier: Ed25519UpdateVerifier(), installer: MacUpdateInstaller())
        self.init(
            service: updater, running: running, settings: settings, defaults: defaults,
            relaunch: { AppRelauncher.relaunchAfterExit(app: $0) }, quit: { NSApp.terminate(nil) })
    }
}
