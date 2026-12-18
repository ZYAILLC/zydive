// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import AppKit
import MacBridge
import Observation

/// "Check Now", the optional automatic check, download and install.
///
/// Flow: check (one request for the signed `latest.json`), then "Download
/// and Install" (download, verify the hash and the new app's signature and
/// team, stage it next to the app), then "Restart to Install" (never while
/// a task or live conversation runs). Nothing is sent until the user clicks
/// or turns on the automatic check, which only tells about a new version.
@MainActor @Observable
final class UpdateController {
    private(set) var phase: UpdatePhase = .idle
    /// Why the last click could not go ahead now, without leaving the phase
    /// (installing while a task runs).
    private(set) var note: UpdateFailure?

    @ObservationIgnored let running: RunningApp
    @ObservationIgnored private let updater: Updater
    @ObservationIgnored private let settings: SettingsModel
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var ticker: Task<Void, Never>?
    /// True while a task or live conversation runs; installing waits.
    @ObservationIgnored var isBusy: () -> Bool = { false }
    /// Called after the new version is in place and its launch is arranged.
    @ObservationIgnored var quit: () -> Void = { NSApp.terminate(nil) }

    static let lastCheckKey = "update.lastCheck"

    init(settings: SettingsModel, defaults: UserDefaults = .standard, bundle: Bundle = .main) {
        self.settings = settings
        self.defaults = defaults
        let version = (bundle.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap(UpdateVersion.init)
        running = RunningApp(
            url: bundle.bundleURL, bundleID: bundle.bundleIdentifier ?? Brand.bundleID,
            version: version ?? UpdateVersion(major: 0, minor: 0, patch: 0))
        updater = Updater(
            feed: .github, keys: UpdateKeys.decode(UpdateKeys.trusted), running: running,
            workFolder: DataDirectory.standard().url.appending(path: "Updates", directoryHint: .isDirectory),
            transport: URLSessionUpdateTransport(), verifier: Ed25519UpdateVerifier(), installer: MacUpdateInstaller())
    }

    var automatic: Bool { settings.settings.checkUpdatesAutomatically }

    func setAutomatic(_ on: Bool) {
        settings.update { $0.checkUpdatesAutomatically = on }
        if on { tick() }
    }

    /// The version waiting to be downloaded or installed, for the menu.
    var offeredVersion: UpdateVersion? { phase.offeredVersion }

    /// Removes what an earlier session left (a staged copy the user never
    /// installed), then asks hourly whether the automatic check is due.
    func start() {
        let updater = updater
        Task { await updater.discard() }
        ticker = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .seconds(UpdatePolicy.tick))
            }
        }
    }

    func stop() {
        ticker?.cancel()
        ticker = nil
    }

    /// The automatic check never interrupts an offer, a download or a staged update.
    private func tick() {
        switch phase {
        case .idle, .upToDate, .failed: check(.automatic)
        default: break
        }
    }

    func checkNow() { check(.user) }

    private func check(_ trigger: UpdateCheckTrigger) {
        guard !phase.isWorking else { return }
        let last = defaults.object(forKey: Self.lastCheckKey) as? Date
        guard UpdatePolicy.isDue(trigger, automatic: automatic, lastCheck: last, now: Date()) else { return }
        let before = phase
        if trigger == .user {
            note = nil
            phase = .checking
        }
        let updater = updater
        Task {
            let result = await updater.check()
            self.defaults.set(Date(), forKey: Self.lastCheckKey)
            switch UpdatePolicy.next(after: result, trigger: trigger, now: Date()) {
            case .offer(let offer): self.phase = .available(offer)
            case .show(let shown): self.phase = shown
            case .stayQuiet: self.phase = before
            }
        }
    }

    /// "Download and Install": download, verify and stage.
    func download() {
        guard case .available(let offer) = phase else { return }
        note = nil
        phase = .downloading(offer, fraction: 0)
        let updater = updater
        Task { [weak self] in
            let result = await updater.prepare(offer) { fraction in
                Task { @MainActor in self?.downloaded(fraction) }
            }
            switch result {
            case .success(let staged): self?.phase = .ready(staged)
            case .failure(let failure): self?.phase = .failed(failure)
            }
        }
    }

    private func downloaded(_ fraction: Double) {
        guard case .downloading(let offer, let old) = phase, fraction > old else { return }
        phase = .downloading(offer, fraction: fraction)
    }

    /// "Restart to Install": swap the app, arrange its launch, quit.
    func installAndRestart() {
        guard case .ready(let staged) = phase else { return }
        // The staged copy stays while a task runs; the next click tries again.
        note = UpdatePolicy.installGate(busy: isBusy())
        guard note == nil else { return }
        phase = .installing
        let updater = updater
        let app = running.url
        Task {
            if let failure = await updater.install(staged) {
                self.phase = .failed(failure)
                return
            }
            _ = AppRelauncher.relaunchAfterExit(app: app)
            self.quit()
        }
    }
}
