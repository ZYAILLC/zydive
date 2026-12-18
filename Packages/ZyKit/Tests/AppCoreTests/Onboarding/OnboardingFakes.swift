import AppCore
import Foundation
import TestSupport

/// A connector that answers from a script and records every call. It never
/// touches the network, the keychain or the browser.
@MainActor
final class FakeConnector: OnboardingConnecting {
    var signInResult: Result<ConnectedAI, ConnectFailure> = .success(FakeConnector.chatGPT)
    /// When set, sign-in waits here until `finishSignIn` or `cancelSignIn`.
    var holdSignIn = false
    private var pendingSignIn: CheckedContinuation<ConnectedAI, any Error>?
    var keyResult: Result<[String], ConnectFailure> = .success(["gpt-5.2", "gpt-5.2-mini"])
    var localResult: Result<[String], ConnectFailure> = .success(["qwen3-vl:8b"])
    var saveFailure: ConnectFailure?
    var agy = false

    private(set) var calls: [String] = []
    /// Keys handed to `checkKey` and `saveKey`, to prove the typed key goes
    /// only there (and nowhere else).
    private(set) var keysSeen: [String] = []

    static let chatGPT = ConnectedAI(
        kind: .chatGPT, model: ModelChoice(vendor: "chatgpt", model: "gpt-5.2"),
        recipient: RecipientName(en: "OpenAI", zhHans: "OpenAI"), onThisMac: false,
        taskConsents: [
            ConsentTarget(vendor: "chatgpt-signin", address: "https://auth.openai.com", categories: []),
            ConsentTarget(vendor: "chatgpt", address: "https://api.openai.com/v1", categories: ConsentCategory.task),
        ])

    func signInWithChatGPT(enablePlanUsage: Bool) async throws -> ConnectedAI {
        calls.append(enablePlanUsage ? "signIn(enablePlanUsage)" : "signIn")
        if holdSignIn {
            return try await withCheckedThrowingContinuation { pendingSignIn = $0 }
        }
        return try signInResult.get()
    }

    func finishSignIn() {
        pendingSignIn?.resume(with: signInResult.mapError { $0 as any Error })
        pendingSignIn = nil
    }

    func cancelSignIn() {
        calls.append("cancelSignIn")
        pendingSignIn?.resume(throwing: ConnectFailure.cancelled)
        pendingSignIn = nil
    }

    func keyVendors() -> [KeyVendor] {
        [
            KeyVendor(id: "openai", name: RecipientName(en: "OpenAI", zhHans: "OpenAI"), region: nil, docsURL: nil),
            KeyVendor(
                id: "qwen-cn", name: RecipientName(en: "Qwen", zhHans: "通义千问"), region: .china, docsURL: nil),
        ]
    }

    func checkKey(_ key: String, vendor: String) async throws -> [String] {
        calls.append("checkKey(\(vendor))")
        keysSeen.append(key)
        return try keyResult.get()
    }

    func saveKey(_ key: String, vendor: String, model: String) throws -> ConnectedAI {
        calls.append("saveKey(\(vendor),\(model))")
        keysSeen.append(key)
        if let saveFailure { throw saveFailure }
        return ConnectedAI(
            kind: .apiKey, model: ModelChoice(vendor: vendor, model: model),
            recipient: RecipientName(en: "OpenAI", zhHans: "OpenAI"), onThisMac: false,
            taskConsents: [ConsentTarget(vendor: vendor, address: "https://api.openai.com/v1", categories: ConsentCategory.task)])
    }

    func localServers() -> [LocalServer] {
        [
            LocalServer(id: "ollama", name: RecipientName(en: "Ollama", zhHans: "Ollama")),
            LocalServer(id: "lmstudio", name: RecipientName(en: "LM Studio", zhHans: "LM Studio")),
        ]
    }

    func localModels(server: String) async throws -> [String] {
        calls.append("localModels(\(server))")
        return try localResult.get()
    }

    func useLocal(server: String, model: String) -> ConnectedAI {
        calls.append("useLocal(\(server),\(model))")
        return ConnectedAI(
            kind: .local, model: ModelChoice(vendor: server, model: model, endpoint: nil),
            recipient: RecipientName(en: "Ollama", zhHans: "Ollama"), onThisMac: true,
            taskConsents: [ConsentTarget(vendor: server, address: "http://localhost:11434/v1", categories: ConsentCategory.task)])
    }

    func agyInstalled() -> Bool {
        calls.append("agyInstalled")
        return agy
    }
}

/// Permissions as a test sets them. Requests and "open System Settings"
/// are recorded; nothing reaches the system.
@MainActor
final class FakePermissions: PermissionAccess {
    var statuses: [PermissionKind: PermissionStatus] = [
        .screenRecording: .notGranted, .accessibility: .notGranted, .inputMonitoring: .notGranted,
        .microphone: .notDetermined,
    ]
    /// What a request turns the status into (the user's answer in the dialog).
    var answers: [PermissionKind: PermissionStatus] = [:]
    private(set) var requests: [PermissionKind] = []
    private(set) var opened: [PermissionKind] = []
    private(set) var reads = 0

    func status(_ kind: PermissionKind) -> PermissionStatus {
        reads += 1
        return statuses[kind] ?? .notGranted
    }

    func request(_ kind: PermissionKind) async {
        requests.append(kind)
        if let answer = answers[kind] { statuses[kind] = answer }
    }

    func openSettings(_ kind: PermissionKind) {
        opened.append(kind)
    }

    func grantAll() {
        for kind in PermissionKind.allCases { statuses[kind] = .granted }
    }
}

/// One onboarding model over in-memory settings and progress.
@MainActor
struct OnboardingHarness {
    let backend: MemorySettingsBackend
    let settings: SettingsStore
    let store: OnboardingProgressStore
    let connector: FakeConnector
    let permissions: FakePermissions
    let clock = ManualClock()
    let model: OnboardingModel
    let endings: Box<[OnboardingModel.Ending]>

    final class Box<T> {
        var value: T
        init(_ value: T) { self.value = value }
    }

    init(
        backend: MemorySettingsBackend = MemorySettingsBackend(), connector: FakeConnector = FakeConnector(),
        permissions: FakePermissions = FakePermissions(), apps: [ShareableApp] = []
    ) {
        self.backend = backend
        self.connector = connector
        self.permissions = permissions
        settings = SettingsStore(backend: backend)
        store = OnboardingProgressStore(backend: backend)
        model = OnboardingModel(
            settings: settings, store: store, connector: connector, access: permissions, clock: clock,
            listApps: { apps })
        let endings = Box<[OnboardingModel.Ending]>([])
        model.onEnd = { endings.value.append($0) }
        self.endings = endings
    }

    /// The same stored data opened again, as on the next launch.
    func relaunch() -> OnboardingHarness {
        OnboardingHarness(backend: backend, connector: connector, permissions: permissions)
    }
}

/// Lets the model's own tasks (sign-in) run to their next suspension.
@MainActor
func settle(_ rounds: Int = 50) async {
    for _ in 0..<rounds { await Task.yield() }
}
