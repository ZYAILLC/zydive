// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// What `UpdateController` asks of the update machinery: `Updater` in the
/// app, a scripted fake in tests.
public protocol UpdateService: Sendable {
    func check() async -> UpdateCheckResult
    func prepare(_ offer: UpdateOffer, progress: @escaping @Sendable (Double) -> Void) async
        -> Result<StagedUpdate, UpdateFailure>
    func install(_ staged: StagedUpdate) async -> UpdateFailure?
    func discard() async
}

extension Updater: UpdateService {}

/// "Check Now", the optional automatic check, download and install.
///
/// Flow: check (one request for the signed `latest.json`), then "Download
/// and Install" (download, verify the hash and the new app's signature and
/// team, stage it next to the app), then "Restart to Install" (never while
/// a task or live conversation runs). Nothing is sent until the user clicks
/// or turns on the automatic check, which only tells about a new version.
///
/// One check runs at a time. A click while the automatic check runs joins
/// it (its answer is then shown as the click's), and an answer is applied
/// only while the flow is still where the check left it.
@MainActor @Observable
public final class UpdateController {
    public private(set) var phase: UpdatePhase = .idle
    /// Why the last click could not go ahead now, without leaving the phase
    /// (installing while a task runs).
    public private(set) var note: UpdateFailure?

    @ObservationIgnored public let running: RunningApp
    @ObservationIgnored private let service: any UpdateService
    @ObservationIgnored private let settings: SettingsModel
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let log: AppLog?
    /// Arranges for `running.url` to open once this process has quit;
    /// false when that could not be arranged.
    @ObservationIgnored private let relaunch: (URL) -> Bool
    /// Quits the app (after the relaunch is arranged).
    @ObservationIgnored private let quit: () -> Void
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var inFlight: InFlightCheck?
    @ObservationIgnored private var checkCount = 0
    /// The last download or install started.
    @ObservationIgnored private var work: Task<Void, Never>?
    /// True while a task or live conversation runs; installing waits.
    @ObservationIgnored public var isBusy: () -> Bool = { false }

    public static let lastCheckKey = "update.lastCheck"
    /// The failure code logged when the new version is installed but could not be reopened.
    static let relaunchFailedCode = "relaunchFailed"

    /// The check under way.
    private struct InFlightCheck {
        let id: Int
        /// `.automatic` until a click joins it.
        var trigger: UpdateCheckTrigger
        /// The phase the answer may replace; any other phase means the flow
        /// moved on and the answer is stale.
        var expected: UpdatePhase
        /// Where an automatic check that keeps quiet leaves the flow.
        let before: UpdatePhase
        let task: Task<Void, Never>
    }

    public init(
        service: any UpdateService, running: RunningApp, settings: SettingsModel, defaults: UserDefaults = .standard,
        log: AppLog? = nil, relaunch: @escaping (URL) -> Bool, quit: @escaping () -> Void
    ) {
        self.service = service
        self.running = running
        self.settings = settings
        self.defaults = defaults
        self.log = log
        self.relaunch = relaunch
        self.quit = quit
    }

    public var automatic: Bool { settings.settings.checkUpdatesAutomatically }

    public func setAutomatic(_ on: Bool) {
        settings.update { $0.checkUpdatesAutomatically = on }
        if on { tick() }
    }

    /// The version waiting to be downloaded or installed, for the menu.
    public var offeredVersion: UpdateVersion? { phase.offeredVersion }

    /// Removes what an earlier session left (a staged copy the user never
    /// installed), then asks hourly whether the automatic check is due.
    public func start() {
        let service = service
        Task { await service.discard() }
        ticker = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .seconds(UpdatePolicy.tick))
            }
        }
    }

    public func stop() {
        ticker?.cancel()
        ticker = nil
    }

    /// The automatic check never interrupts an offer, a download or a staged update.
    func tick() {
        switch phase {
        case .idle, .upToDate, .failed: check(.automatic)
        default: break
        }
    }

    public func checkNow() { check(.user) }

    private func check(_ trigger: UpdateCheckTrigger) {
        if var current = inFlight {
            // Never a second request: a click joins the automatic check.
            if trigger == .user, current.trigger == .automatic {
                note = nil
                phase = .checking
                current.trigger = .user
                current.expected = .checking
                inFlight = current
            }
            return
        }
        guard !phase.isWorking else { return }
        if case .installed = phase { return }
        let last = defaults.object(forKey: Self.lastCheckKey) as? Date
        guard UpdatePolicy.isDue(trigger, automatic: automatic, lastCheck: last, now: Date()) else { return }
        let before = phase
        if trigger == .user {
            note = nil
            phase = .checking
        }
        checkCount += 1
        let id = checkCount
        let service = service
        // Runs on the main actor, so it starts only after `inFlight` is set.
        let task = Task { [weak self] in
            let result = await service.check()
            self?.finishCheck(id, result)
        }
        inFlight = InFlightCheck(id: id, trigger: trigger, expected: phase, before: before, task: task)
    }

    private func finishCheck(_ id: Int, _ result: UpdateCheckResult) {
        guard let current = inFlight, current.id == id else { return }
        inFlight = nil
        defaults.set(Date(), forKey: Self.lastCheckKey)
        guard phase == current.expected else { return }
        switch UpdatePolicy.next(after: result, trigger: current.trigger, now: Date()) {
        case .offer(let offer): phase = .available(offer)
        case .show(let shown): phase = shown
        case .stayQuiet: phase = current.before
        }
    }

    /// "Download and Install": download, verify and stage.
    public func download() {
        guard case .available(let offer) = phase else { return }
        note = nil
        phase = .downloading(offer, fraction: 0)
        let service = service
        work = Task { [weak self] in
            let result = await service.prepare(offer) { fraction in
                Task { @MainActor in self?.downloaded(fraction) }
            }
            self?.finishDownload(offer, result)
        }
    }

    private func downloaded(_ fraction: Double) {
        guard case .downloading(let offer, let old) = phase, fraction > old else { return }
        phase = .downloading(offer, fraction: fraction)
    }

    private func finishDownload(_ offer: UpdateOffer, _ result: Result<StagedUpdate, UpdateFailure>) {
        guard case .downloading(let current, _) = phase, current == offer else { return }
        switch result {
        case .success(let staged): phase = .ready(staged)
        case .failure(let failure): phase = .failed(failure)
        }
    }

    /// "Restart to Install": swap the app, arrange its launch, quit.
    public func installAndRestart() {
        guard case .ready(let staged) = phase else { return }
        // The staged copy stays while a task runs; the next click tries again.
        note = UpdatePolicy.installGate(busy: isBusy())
        guard note == nil else { return }
        phase = .installing
        let service = service
        work = Task { [weak self] in
            let failure = await service.install(staged)
            await self?.finishInstall(staged, failure)
        }
    }

    private func finishInstall(_ staged: StagedUpdate, _ failure: UpdateFailure?) async {
        if let failure {
            phase = .failed(failure)
            return
        }
        if relaunch(running.url) {
            quit()
            return
        }
        // Quitting now would leave nothing to open the app again: stay
        // open and ask the user to quit and reopen it.
        phase = .installed(staged.offer.manifest.version)
        await log?.event("update_relaunch", ["result": .code("failed"), "failure": .code(Self.relaunchFailedCode)])
    }

    /// "Quit" once the new version is installed but could not be reopened.
    public func quitToReopen() {
        guard case .installed = phase else { return }
        quit()
    }

    /// Waits for the check, download or install under way (for tests).
    func settled() async {
        if let task = inFlight?.task { await task.value }
        if let work { await work.value }
    }
}
