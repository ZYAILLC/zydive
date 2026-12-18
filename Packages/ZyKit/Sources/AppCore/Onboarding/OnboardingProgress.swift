import Foundation

/// Where an unfinished onboarding stopped, so the next launch continues
/// there. Holds no secrets: keys and sign-in tokens stay in the keychain;
/// this only remembers which AI was connected and what was chosen.
public struct OnboardingProgress: Hashable, Sendable, Codable {
    public var step: OnboardingStep = .chooseAI
    /// The card the user picked in the first step.
    public var selected: AIKind?
    /// What was connected in the first step, by kind.
    public var connections: [AIKind: ConnectedAI] = [:]
    /// Permissions whose system request was already shown once.
    public var requested: Set<PermissionKind> = []
    /// The user chose "Set up later" on the permissions step: the next
    /// launch opens that step again and says why it is needed.
    public var permissionsDeferred = false
    /// Continued without the microphone: typing only.
    public var microphoneSkipped = false
    /// The next task the user starts is a dry run (set when onboarding ends).
    public var firstRunIsDryRun = false

    public init() {}

    /// The connection of the selected card, if it is connected.
    public var selectedConnection: ConnectedAI? { selected.flatMap { connections[$0] } }

    enum CodingKeys: String, CodingKey {
        case step, selected, connections, requested, permissionsDeferred, microphoneSkipped, firstRunIsDryRun
    }

    // Field by field: a value from another build that does not read falls
    // back alone instead of losing the whole record.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        step = (try? c.decodeIfPresent(OnboardingStep.self, forKey: .step)) ?? .chooseAI
        selected = (try? c.decodeIfPresent(AIKind.self, forKey: .selected)) ?? nil
        let list = (try? c.decodeIfPresent([ConnectedAI].self, forKey: .connections)) ?? nil
        connections = Dictionary((list ?? []).map { ($0.kind, $0) }, uniquingKeysWith: { _, last in last })
        let asked = (try? c.decodeIfPresent([String].self, forKey: .requested)) ?? nil
        requested = Set((asked ?? []).compactMap(PermissionKind.init(rawValue:)))
        permissionsDeferred = (try? c.decodeIfPresent(Bool.self, forKey: .permissionsDeferred)) ?? false
        microphoneSkipped = (try? c.decodeIfPresent(Bool.self, forKey: .microphoneSkipped)) ?? false
        firstRunIsDryRun = (try? c.decodeIfPresent(Bool.self, forKey: .firstRunIsDryRun)) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(step, forKey: .step)
        try c.encodeIfPresent(selected, forKey: .selected)
        try c.encode(AIKind.allCases.compactMap { connections[$0] }, forKey: .connections)
        try c.encode(requested.map(\.rawValue).sorted(), forKey: .requested)
        try c.encode(permissionsDeferred, forKey: .permissionsDeferred)
        try c.encode(microphoneSkipped, forKey: .microphoneSkipped)
        try c.encode(firstRunIsDryRun, forKey: .firstRunIsDryRun)
    }
}

/// Keeps `OnboardingProgress` next to the settings (the same backend, its
/// own key), saved after every change.
public final class OnboardingProgressStore: @unchecked Sendable {
    // @unchecked: all mutable state is behind `lock`.
    public static let defaultsKey = "onboardingProgress"

    private let backend: any SettingsBackend
    private let lock = NSLock()
    private var value: OnboardingProgress

    public init(backend: any SettingsBackend = UserDefaultsSettingsBackend()) {
        self.backend = backend
        value =
            backend.data(forKey: Self.defaultsKey).flatMap { try? JSONDecoder().decode(OnboardingProgress.self, from: $0) }
            ?? OnboardingProgress()
    }

    public var current: OnboardingProgress { lock.withLock { value } }

    @discardableResult
    public func update(_ change: (inout OnboardingProgress) -> Void) -> OnboardingProgress {
        lock.withLock {
            var next = value
            change(&next)
            guard next != value else { return value }
            value = next
            backend.set(try? Self.encoder.encode(next), forKey: Self.defaultsKey)
            return next
        }
    }

    /// Forgets everything ("Delete all local data").
    public func erase() {
        lock.withLock {
            value = OnboardingProgress()
            backend.set(nil, forKey: Self.defaultsKey)
        }
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return e
    }()
}

/// The first task after onboarding is a dry run: the steps are shown and
/// nothing is clicked. Consumed by the first task, whatever its mode.
public struct FirstRunDryRun: Sendable {
    public let progress: OnboardingProgressStore

    public init(progress: OnboardingProgressStore) {
        self.progress = progress
    }

    /// The mode the task starting now runs in.
    public func mode(for requested: RunMode) -> RunMode {
        var pending = false
        progress.update { p in
            pending = p.firstRunIsDryRun
            p.firstRunIsDryRun = false
        }
        return pending ? .dryRun : requested
    }
}

/// What to do about onboarding when the app starts.
public enum OnboardingLaunch: Hashable, Sendable {
    /// Onboarding is done and nothing is missing.
    case none
    /// Open onboarding at this step.
    case show(OnboardingStep)

    /// Unfinished onboarding opens where it stopped. A step that needs an
    /// earlier one (agreeing needs a connected AI) falls back to that one.
    public static func decide(settings: AppSettings, progress: OnboardingProgress) -> OnboardingLaunch {
        guard !settings.onboardingDone else { return .none }
        var step = progress.step
        if step > .chooseAI, progress.selectedConnection == nil { step = .chooseAI }
        if step > .whatIsSent, settings.taskModel == nil { step = .whatIsSent }
        return .show(step)
    }
}
