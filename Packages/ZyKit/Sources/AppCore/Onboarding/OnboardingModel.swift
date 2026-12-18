import Foundation

/// Everything the onboarding window shows and does, without any view code:
/// the window binds to it, tests drive it with fake services and a manual
/// clock. Every button of the window calls one method here.
///
/// Rules it keeps:
/// - Continue on the first step needs the selected AI connected.
/// - "Agree and continue" records the consent (vendor, address, content
///   kinds, notice version, time) and makes the AI the task model; nothing
///   with user content can be sent to it before.
/// - The permissions step polls once a second while it shows; Continue
///   needs every required permission; the microphone can be skipped.
///   "Set up later" closes the window and the next launch returns there.
/// - Every change is saved at once, so closing the window at any point and
///   opening the app again continues where it stopped.
@MainActor @Observable
public final class OnboardingModel {
    /// What ended the window.
    public enum Ending: Hashable, Sendable {
        /// "Done" on the last step.
        case finished
        /// Done by trying one of the example sentences (as a dry run).
        case tryExample(String)
        /// "Set up later" on the permissions step.
        case setUpLater
        /// The window was closed early; the next launch continues.
        case closed
    }

    /// A connect action in progress or its result.
    public enum Activity: Hashable, Sendable {
        case idle
        case working
        case failed(ConnectFailure)

        public var failure: ConnectFailure? {
            if case .failed(let f) = self { return f }
            return nil
        }
    }

    /// The panel over the window.
    public enum Overlay: Hashable, Sendable {
        case none
        /// Add an API key.
        case apiKey
        /// Set up a local model.
        case local
        /// Why Antigravity is not available, and how agy is installed.
        case antigravity
    }

    // MARK: State

    public private(set) var progress: OnboardingProgress
    public private(set) var overlay: Overlay = .none

    /// Sign in with ChatGPT.
    public private(set) var chatGPT: Activity = .idle

    // API key form
    public private(set) var keyVendors: [KeyVendor] = []
    public var keyVendorID: String = "" {
        didSet {
            guard keyVendorID != oldValue else { return }
            keyModels = []
            keyModel = nil
            keyCheck = .idle
        }
    }
    /// The typed key. Kept only while the form is open; never logged or saved here.
    public var keyDraft: String = "" {
        didSet {
            guard keyDraft != oldValue else { return }
            keyModels = []
            keyModel = nil
            if keyCheck != .working { keyCheck = .idle }
        }
    }
    public private(set) var keyCheck: Activity = .idle
    public private(set) var keyModels: [String] = []
    public var keyModel: String?

    // Local model form
    public private(set) var localServers: [LocalServer] = []
    public var localServerID: String = "" {
        didSet {
            guard localServerID != oldValue else { return }
            localModels = []
            localModel = nil
            localSearch = .idle
        }
    }
    public private(set) var localSearch: Activity = .idle
    public private(set) var localModels: [String] = []
    public var localModel: String?

    /// `agy` is on this Mac (found, never run).
    public private(set) var agyIsInstalled = false

    /// The share scope, as the settings hold it.
    public private(set) var shareScope: ShareScopeSetting
    /// Apps that can be shared instead of the whole screen.
    public private(set) var shareableApps: [ShareableApp] = []

    public private(set) var permissions: [PermissionKind: PermissionStatus] = [:]

    /// The push-to-talk shortcut the last step shows.
    public private(set) var talkShortcut: Shortcut

    // MARK: Collaborators

    @ObservationIgnored public let settings: SettingsStore
    @ObservationIgnored public let store: OnboardingProgressStore
    @ObservationIgnored let consents: ConsentStore
    @ObservationIgnored let connector: any OnboardingConnecting
    @ObservationIgnored let access: any PermissionAccess
    @ObservationIgnored let clock: any SessionClock
    @ObservationIgnored let listApps: @MainActor () -> [ShareableApp]
    /// How often the permissions step reads the permissions again.
    @ObservationIgnored public let pollInterval: Double
    /// Called once when the window should close.
    @ObservationIgnored public var onEnd: (Ending) -> Void = { _ in }
    /// "Reopen ZyDive" (Screen Recording may need a fresh start).
    @ObservationIgnored public var onReopen: () -> Void = {}
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private var signIn: Task<Void, Never>?
    @ObservationIgnored private var ended = false

    public init(
        settings: SettingsStore, store: OnboardingProgressStore, connector: any OnboardingConnecting,
        access: any PermissionAccess, clock: any SessionClock = SystemSessionClock(),
        listApps: @escaping @MainActor () -> [ShareableApp] = { [] }, pollInterval: Double = 1,
        consents: ConsentStore? = nil
    ) {
        self.settings = settings
        self.store = store
        self.connector = connector
        self.access = access
        self.clock = clock
        self.listApps = listApps
        self.pollInterval = pollInterval
        self.consents = consents ?? ConsentStore(settings: settings)
        progress = store.current
        let current = settings.current
        shareScope = current.shareScope
        talkShortcut = current.shortcuts.talk ?? Shortcut.defaultTalk
    }

    /// Reads what can change while the app was closed and opens the step
    /// the launch decision picked.
    public func start(at step: OnboardingStep? = nil) {
        if let step { save { $0.step = step } }
        agyIsInstalled = connector.agyInstalled()
        keyVendors = connector.keyVendors()
        localServers = connector.localServers()
        shareableApps = listApps()
        refreshPermissions()
        stepChanged()
    }

    public var step: OnboardingStep { progress.step }
    public var selected: AIKind? { progress.selected }
    public var selectedConnection: ConnectedAI? { progress.selectedConnection }

    public func connection(_ kind: AIKind) -> ConnectedAI? { progress.connections[kind] }

    // MARK: Step 1: choose an AI

    /// A click on a card. Antigravity is not offered: its card explains.
    public func select(_ kind: AIKind) {
        guard kind.isOffered else {
            overlay = .antigravity
            return
        }
        save { $0.selected = kind }
    }

    /// "Continue with ChatGPT" (or "Turn on plan usage" after it was left off).
    public func connectChatGPT() {
        guard chatGPT != .working else { return }
        save { $0.selected = .chatGPT }
        let enable = chatGPT.failure == .planUsageNotEnabled
        chatGPT = .working
        signIn = Task { [weak self] in
            guard let self else { return }
            do {
                let ai = try await connector.signInWithChatGPT(enablePlanUsage: enable)
                connected(ai)
                chatGPT = .idle
            } catch {
                chatGPT = .failed(Self.failure(error))
            }
        }
    }

    public func cancelChatGPT() {
        connector.cancelSignIn()
    }

    public func openKeyForm() {
        save { $0.selected = .apiKey }
        keyVendors = connector.keyVendors()
        if keyVendorID.isEmpty || !keyVendors.contains(where: { $0.id == keyVendorID }) {
            keyVendorID = keyVendors.first?.id ?? ""
        }
        keyDraft = ""
        overlay = .apiKey
    }

    public var canCheckKey: Bool {
        !keyVendorID.isEmpty && !keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && keyCheck != .working
    }

    /// "Check key": the vendor's smallest request; lists its models.
    public func checkKey() async {
        guard canCheckKey else { return }
        let vendor = keyVendorID
        let key = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        keyCheck = .working
        do {
            let models = try await connector.checkKey(key, vendor: vendor)
            // The form changed while checking: that answer is stale.
            guard vendor == keyVendorID, key == keyDraft.trimmingCharacters(in: .whitespacesAndNewlines) else {
                keyCheck = .idle
                return
            }
            guard !models.isEmpty else {
                keyCheck = .failed(.noModels)
                return
            }
            keyModels = models
            keyModel = models.first
            keyCheck = .idle
        } catch {
            keyCheck = .failed(Self.failure(error))
        }
    }

    public var canSaveKey: Bool {
        keyCheck == .idle && !keyModels.isEmpty && keyModel.map(keyModels.contains) == true
    }

    /// "Use this key": saves it to the keychain and connects.
    public func saveKey() {
        guard canSaveKey, let model = keyModel else { return }
        do {
            let ai = try connector.saveKey(
                keyDraft.trimmingCharacters(in: .whitespacesAndNewlines), vendor: keyVendorID, model: model)
            connected(ai)
            closeOverlay()
        } catch {
            keyCheck = .failed(Self.failure(error))
        }
    }

    public func openLocalForm() {
        save { $0.selected = .local }
        localServers = connector.localServers()
        if localServerID.isEmpty || !localServers.contains(where: { $0.id == localServerID }) {
            localServerID = localServers.first?.id ?? ""
        }
        overlay = .local
    }

    /// "Find models" on the local form.
    public func findLocalModels() async {
        guard !localServerID.isEmpty, localSearch != .working else { return }
        let server = localServerID
        localSearch = .working
        do {
            let models = try await connector.localModels(server: server)
            guard server == localServerID else {
                localSearch = .idle
                return
            }
            guard !models.isEmpty else {
                localSearch = .failed(.noModels)
                return
            }
            localModels = models
            localModel = models.first
            localSearch = .idle
        } catch {
            localSearch = .failed(Self.failure(error))
        }
    }

    public var canUseLocal: Bool { localSearch == .idle && localModel.map(localModels.contains) == true }

    public func useLocalModel() {
        guard canUseLocal, let model = localModel else { return }
        connected(connector.useLocal(server: localServerID, model: model))
        closeOverlay()
    }

    public func showAntigravityHelp() { overlay = .antigravity }

    /// Close (or Cancel) on any panel. The typed key goes with it.
    public func closeOverlay() {
        if overlay == .apiKey {
            keyDraft = ""
            keyModels = []
            keyModel = nil
            keyCheck = .idle
        }
        overlay = .none
    }

    private func connected(_ ai: ConnectedAI) {
        save { p in
            p.connections[ai.kind] = ai
            p.selected = ai.kind
        }
    }

    // MARK: Step 2: what is sent

    /// Share the whole screen, or only one app.
    public func setShareScope(_ scope: ShareScopeSetting) {
        shareScope = settings.update { $0.shareScope = scope }.shareScope
    }

    /// The name of the app shared instead of the screen, when it is one.
    public var sharedAppName: String? {
        guard case .app(let id) = shareScope else { return nil }
        return shareableApps.first { $0.bundleID == id }?.name ?? id
    }

    // MARK: Step 3: permissions

    public func status(_ kind: PermissionKind) -> PermissionStatus { permissions[kind] ?? .notGranted }

    public func action(_ kind: PermissionKind) -> PermissionAction {
        PermissionAction.for(kind, status: status(kind), requestedBefore: progress.requested.contains(kind))
    }

    public var requiredPermissionsGranted: Bool { PermissionKind.required.allSatisfy { status($0).isGranted } }

    /// Screen Recording was asked for and still reads as off: macOS may
    /// only apply it after the app starts again.
    public var suggestReopen: Bool {
        progress.requested.contains(.screenRecording) && !status(.screenRecording).isGranted
    }

    /// The row's button.
    public func tapPermission(_ kind: PermissionKind) async {
        let firstTime = !progress.requested.contains(kind)
        switch action(kind) {
        case .none:
            return
        case .allow:
            save { $0.requested.insert(kind) }
            await access.request(kind)
        case .openSettings:
            save { $0.requested.insert(kind) }
            // Accessibility's own request only registers the app and points
            // to System Settings; use it the first time.
            if kind == .accessibility, firstTime {
                await access.request(kind)
            } else {
                access.openSettings(kind)
            }
        }
        refreshPermissions()
    }

    public func refreshPermissions() {
        var now: [PermissionKind: PermissionStatus] = [:]
        for kind in PermissionKind.allCases { now[kind] = access.status(kind) }
        if now != permissions { permissions = now }
    }

    /// "Set up later": closes; the next launch opens this step again.
    public func setUpLater() {
        save { $0.permissionsDeferred = true }
        end(.setUpLater)
    }

    public func reopenApp() { onReopen() }

    // MARK: Step 4: try it

    /// A click on an example sentence: ends onboarding and runs it as the dry run.
    public func tryExample(_ text: String) {
        guard step == .tryIt else { return }
        finish(.tryExample(text))
    }

    // MARK: Moving between steps

    public var canContinue: Bool {
        switch step {
        case .chooseAI: selectedConnection != nil && overlay == .none
        case .whatIsSent: selectedConnection != nil
        case .permissions: requiredPermissionsGranted
        case .tryIt: true
        }
    }

    public var canGoBack: Bool { step.previous != nil }

    /// The primary button: Continue, "Agree and continue", Done.
    public func continueTapped() {
        guard canContinue else { return }
        switch step {
        case .chooseAI:
            go(to: .whatIsSent)
        case .whatIsSent:
            guard let ai = selectedConnection else { return }
            agree(to: ai)
            go(to: .permissions)
        case .permissions:
            save { p in
                p.microphoneSkipped = !self.status(.microphone).isGranted
                p.permissionsDeferred = false
            }
            go(to: .tryIt)
        case .tryIt:
            finish(.finished)
        }
    }

    public func back() {
        guard let previous = step.previous else { return }
        go(to: previous)
    }

    /// The window's close button: everything so far is kept.
    public func windowClosed() {
        end(.closed)
    }

    private func agree(to ai: ConnectedAI) {
        for target in ai.taskConsents {
            if let scope = target.scope { consents.grant(scope) }
        }
        settings.update { $0.taskModel = ai.model }
    }

    private func finish(_ ending: Ending) {
        settings.update { $0.onboardingDone = true }
        save { p in
            p.firstRunIsDryRun = true
            p.permissionsDeferred = false
        }
        end(ending)
    }

    private func go(to step: OnboardingStep) {
        save { $0.step = step }
        stepChanged()
    }

    private func stepChanged() {
        if step == .permissions {
            refreshPermissions()
            watchPermissions()
        } else {
            watcher?.cancel()
            watcher = nil
        }
    }

    private func end(_ ending: Ending) {
        guard !ended else { return }
        ended = true
        watcher?.cancel()
        watcher = nil
        if chatGPT == .working { connector.cancelSignIn() }
        signIn?.cancel()
        closeOverlay()
        onEnd(ending)
    }

    /// Reads the permissions every `pollInterval` seconds while the
    /// permissions step shows, so a switch turned on in System Settings
    /// turns the row into "Allowed" without a click.
    private func watchPermissions() {
        guard watcher == nil else { return }
        let clock = clock
        let interval = pollInterval
        watcher = Task { [weak self] in
            while !Task.isCancelled {
                do { try await clock.sleep(seconds: interval) } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.refreshPermissions()
            }
        }
    }

    /// True while the permissions are being watched (for tests).
    public var isWatchingPermissions: Bool { watcher != nil }

    private func save(_ change: (inout OnboardingProgress) -> Void) {
        progress = store.update(change)
    }

    static func failure(_ error: any Error) -> ConnectFailure {
        if let f = error as? ConnectFailure { return f }
        if error is CancellationError { return .cancelled }
        return .other
    }
}
