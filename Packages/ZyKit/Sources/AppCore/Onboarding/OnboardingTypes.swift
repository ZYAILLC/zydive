import Foundation

/// The four steps of first-run onboarding, in order.
public enum OnboardingStep: Int, Hashable, Sendable, Codable, CaseIterable, Comparable {
    /// Pick and connect an AI.
    case chooseAI = 0
    /// What is sent, to whom; agree and continue.
    case whatIsSent
    /// Screen Recording, Accessibility, Input Monitoring, Microphone.
    case permissions
    /// Try a sentence; the first task is a dry run.
    case tryIt

    public static func < (a: OnboardingStep, b: OnboardingStep) -> Bool { a.rawValue < b.rawValue }

    public var next: OnboardingStep? { OnboardingStep(rawValue: rawValue + 1) }
    public var previous: OnboardingStep? { OnboardingStep(rawValue: rawValue - 1) }
    /// 1-based, for "Step 2 of 4".
    public var number: Int { rawValue + 1 }
}

/// The ways to give the app a model, as the first step lists them.
public enum AIKind: String, Hashable, Sendable, Codable, CaseIterable {
    /// Sign in with ChatGPT and use the plan.
    case chatGPT
    /// The Antigravity plan through the user's own `agy`. Not offered yet:
    /// it has not been tested with this app, so the card only explains.
    case antigravity
    /// A vendor API key.
    case apiKey
    /// Ollama or LM Studio on this Mac.
    case local

    /// Kinds that can be connected in this build.
    public var isOffered: Bool { self != .antigravity }
}

/// A vendor's name in each interface language (vendor names are data, not
/// interface strings).
public struct RecipientName: Hashable, Sendable, Codable {
    public var en: String
    public var zhHans: String

    public init(en: String, zhHans: String) {
        self.en = en
        self.zhHans = zhHans
    }

    public func name(for language: AppLanguage) -> String {
        switch language {
        case .english: en
        case .simplifiedChinese: zhHans
        }
    }
}

/// One vendor, address and set of content kinds to agree to, in a form that
/// can be kept with the onboarding progress.
public struct ConsentTarget: Hashable, Sendable, Codable {
    public var vendor: String
    /// The service address; checked again when turned into a scope.
    public var address: String
    public var categories: Set<ConsentCategory>

    public init(vendor: String, address: String, categories: Set<ConsentCategory>) {
        self.vendor = vendor
        self.address = address
        self.categories = categories
    }

    public init(_ scope: ConsentScope) {
        self.init(vendor: scope.vendor, address: scope.address.normalized, categories: scope.categories)
    }

    /// The scope, or nil when the address no longer passes the address rules.
    public var scope: ConsentScope? {
        guard let address = try? ServiceAddress(address) else { return nil }
        return ConsentScope(vendor: vendor, address: address, categories: categories)
    }
}

/// An AI the user connected in the first step, ready to be agreed to.
public struct ConnectedAI: Hashable, Sendable, Codable {
    public var kind: AIKind
    /// What runs tasks once the user agreed.
    public var model: ModelChoice
    /// Who receives the data ("OpenAI", "Ollama").
    public var recipient: RecipientName
    /// The service runs on this Mac: nothing leaves it.
    public var onThisMac: Bool
    /// Recorded when the user agrees in the second step: task content to
    /// this AI's services.
    public var taskConsents: [ConsentTarget]

    public init(kind: AIKind, model: ModelChoice, recipient: RecipientName, onThisMac: Bool, taskConsents: [ConsentTarget]) {
        self.kind = kind
        self.model = model
        self.recipient = recipient
        self.onThisMac = onThisMac
        self.taskConsents = taskConsents
    }
}

/// Why connecting did not work. Codes only; the interface words them.
public enum ConnectFailure: String, Error, Hashable, Sendable, Codable {
    /// The user cancelled (sign-in window, sheet).
    case cancelled
    /// The browser sign-in did not come back in time.
    case timedOut = "timed_out"
    /// Signed in, but the ChatGPT plan may not be used by this app yet.
    case planUsageNotEnabled = "plan_usage_not_enabled"
    /// The key is not accepted.
    case badKey = "bad_key"
    /// The key has no credit or quota left.
    case noCredit = "no_credit"
    /// The vendor does not serve this country or region.
    case regionUnsupported = "region_unsupported"
    /// The network or the service could not be reached.
    case network
    /// The local server is not running.
    case notRunning = "not_running"
    /// The service answered, but listed no model.
    case noModels = "no_models"
    /// The key could not be saved to the keychain.
    case keychain
    /// Anything else.
    case other
}

/// A macOS permission the app asks for in the third step.
public enum PermissionKind: String, Hashable, Sendable, Codable, CaseIterable {
    case screenRecording
    case accessibility
    /// Watching keys (Esc twice, takeover detection). Asked for until a
    /// fresh grant of the signed app shows Accessibility alone is enough.
    case inputMonitoring
    case microphone

    /// The app cannot work without it; Microphone can be skipped (typing only).
    public var isRequired: Bool { self != .microphone }

    public static let required: [PermissionKind] = allCases.filter(\.isRequired)
}

/// What the system says about one permission.
public enum PermissionStatus: String, Hashable, Sendable, Codable {
    case granted
    /// Never asked (only the microphone can tell this apart).
    case notDetermined = "not_determined"
    /// Asked and refused, or not granted in System Settings.
    case notGranted = "not_granted"

    public var isGranted: Bool { self == .granted }
}

/// The button a permission row shows.
public enum PermissionAction: Hashable, Sendable {
    /// Already allowed: a check mark, no button.
    case none
    /// Ask through the system's own request (its dialog, first time only).
    case allow
    /// The system will not ask again: open the right pane of System Settings.
    case openSettings

    /// The row's button: Accessibility is always granted in System Settings
    /// (its request only shows a pointer there); the microphone can be asked
    /// for until it has been answered; the others are asked once, then
    /// changed in System Settings.
    public static func `for`(_ kind: PermissionKind, status: PermissionStatus, requestedBefore: Bool) -> PermissionAction {
        if status.isGranted { return .none }
        switch kind {
        case .accessibility: return .openSettings
        case .microphone: return status == .notDetermined ? .allow : .openSettings
        case .screenRecording, .inputMonitoring: return requestedBefore ? .openSettings : .allow
        }
    }
}

/// An app the user can share instead of the whole screen.
public struct ShareableApp: Hashable, Sendable, Identifiable {
    public var bundleID: String
    public var name: String
    public var id: String { bundleID }

    public init(bundleID: String, name: String) {
        self.bundleID = bundleID
        self.name = name
    }
}

/// A vendor that takes an API key, as the key form lists it.
public struct KeyVendor: Hashable, Sendable, Identifiable {
    public var id: String
    public var name: RecipientName
    /// "China" / "International" for vendors with two services; nil otherwise.
    public var region: KeyRegion?
    /// Where the vendor documents its API, for the "Where to get a key" link.
    public var docsURL: URL?

    public init(id: String, name: RecipientName, region: KeyRegion?, docsURL: URL?) {
        self.id = id
        self.name = name
        self.region = region
        self.docsURL = docsURL
    }
}

public enum KeyRegion: String, Hashable, Sendable {
    case china, international
}

/// A model server on this Mac the local form offers.
public struct LocalServer: Hashable, Sendable, Identifiable {
    public var id: String
    public var name: RecipientName

    public init(id: String, name: RecipientName) {
        self.id = id
        self.name = name
    }
}
