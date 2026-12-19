// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// Everything the user sets, stored as one versioned JSON value
/// (`SettingsStore`). Every field has a default, so settings saved by an
/// older build (fewer fields) read fine, and a field that does not read
/// (wrong type, a value this build does not know, out of range) falls back
/// to its default on its own without touching the others.
///
/// A field's meaning never changes once released: a different meaning gets
/// a new key. That is what lets an older build write back settings it got
/// from a newer one (see `preserved`).
public struct AppSettings: Hashable, Sendable {
    // General
    public var language: AppLanguage = .default
    public var appearance: Appearance = .system
    public var showMenuBarIcon = true
    /// Which display shows the island.
    public var islandScreen: IslandScreen = .pointer
    /// Extra instructions added to every task, at most `customInstructionsLimit` characters.
    public var customInstructions = ""
    public var memoryEnabled = true
    public var historyRetention: HistoryRetention = .days30

    // Models
    /// The model that plans and carries out tasks; nil until one is set up.
    public var taskModel: ModelChoice?
    /// The fast judge for risk and completion checks; nil means none.
    public var judgeModel: ModelChoice?
    /// The realtime conversation model; nil means none.
    public var liveModel: ModelChoice?
    /// What the user agreed to send to which vendor and address
    /// (`ConsentRecord`, checked through `ConsentBook`).
    public var consents: [ConsentRecord] = []
    /// OpenAI-compatible servers at addresses the user entered (https, or
    /// plain http on this Mac only), at most `customEndpointLimit`.
    public var customEndpoints: [CustomEndpoint] = []
    /// Where the user's `agy` is, when it is not in a usual place; nil
    /// looks in the usual places and the login shell's `PATH`.
    public var agyPath: String?

    // Voice
    public var voice = VoiceSettings()

    // Safety and privacy
    public var defaultMode: RunMode = .background
    public var allowTakeover = false
    public var takeoverSensitivity: TakeoverSensitivity = .normal
    /// "Ask me first". Turning it off never removes the questions the safety
    /// rules always ask (see the safety gate); actions from other AI tools
    /// always ask regardless.
    public var askMeFirst = true
    /// Let the judge model decide: a question a fixed safety rule would ask
    /// goes to the judge first, and the user is asked only when the judge
    /// finds the action risky. On by default.
    public var judgeDecides = true
    /// Seconds a confirmation waits for an answer: one of `confirmWaitChoices`.
    public var confirmWaitSeconds = 30
    public var shareScope: ShareScopeSetting = .screen
    /// Apps never shown to the model, by bundle id; nil means "never edited":
    /// the installed password managers apply.
    public var neverLookApps: [String]?
    /// Let other AI tools use this app through the MCP helper. Off by default.
    public var otherAIToolsEnabled = false
    /// OpenAI's Fast mode for models used with an OpenAI API key: replies
    /// come sooner and steadier at a higher price per token.
    public var fastReplies = false
    /// Single-model mode: tasks use the task model alone. No judge model
    /// is called (completion, plan and risk checks); the safety gate works
    /// from its fixed rules and asks the user where it is unsure.
    public var singleModel = false

    // Shortcuts
    public var shortcuts = ShortcutSettings()

    // About
    public var checkUpdatesAutomatically = false
    public var onboardingDone = false

    /// Raw values this build keeps without understanding them: keys it does
    /// not know (written by a newer build) and known keys whose stored value
    /// did not read. They are written back unchanged, so opening an older
    /// build never loses a newer build's settings. A known key leaves this
    /// list once the user changes that setting (`SettingsStore.update`).
    public var preserved: [String: JSONValue] = [:]

    public init() {}

    public static let customInstructionsLimit = 2000
    public static let customEndpointLimit = 8
    public static let confirmWaitChoices = [15, 30, 60]
}

// MARK: - Field types

public enum Appearance: String, Hashable, Sendable, Codable, CaseIterable {
    case system, light, dark
}

/// How long finished tasks stay in History.
public enum HistoryRetention: String, Hashable, Sendable, Codable, CaseIterable {
    case days7 = "7d"
    case days30 = "30d"
    case forever
    /// Nothing is saved.
    case off

    /// Seconds a record is kept; nil for `forever`, 0 for `off`.
    public var seconds: TimeInterval? {
        switch self {
        case .days7: 7 * 86_400
        case .days30: 30 * 86_400
        case .forever: nil
        case .off: 0
        }
    }
}

/// Which display shows the island while no task runs (a running task
/// keeps its display).
public enum IslandScreen: String, Hashable, Sendable, Codable, CaseIterable {
    /// The display with the pointer.
    case pointer
    /// Always the main display.
    case main
}

public enum TakeoverSensitivity: String, Hashable, Sendable, Codable, CaseIterable {
    case low, normal, high
}

/// An OpenAI-compatible server at an address the user entered. Its vendor
/// id follows from the address (`VendorCatalog.custom`), so a changed
/// address is another vendor with its own consent and key.
public struct CustomEndpoint: Hashable, Sendable, Codable {
    /// The base address as entered and checked.
    public var address: String
    /// The name the user gave it; empty shows the host.
    public var name: String
    /// The user ticked that its models can see images (the screen).
    public var seesImages: Bool

    public init(address: String, name: String = "", seesImages: Bool = true) {
        self.address = address
        self.name = name
        self.seesImages = seesImages
    }

    enum CodingKeys: String, CodingKey {
        case address, name, seesImages
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        address = try c.decode(String.self, forKey: .address)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        seesImages = (try? c.decodeIfPresent(Bool.self, forKey: .seesImages)) ?? true
    }
}

/// What the model may see.
public enum ShareScopeSetting: Hashable, Sendable, Codable {
    /// The display under the pointer (or the target app's display).
    case screen
    /// Only the windows of one app, by bundle id.
    case app(bundleID: String)
}

/// One model the user picked.
public struct ModelChoice: Hashable, Sendable, Codable {
    /// Vendor id from the vendor table.
    public var vendor: String
    /// Model id as sent to the API.
    public var model: String
    /// A custom endpoint for local or self-hosted servers; nil uses the vendor's.
    public var endpoint: String?

    public init(vendor: String, model: String, endpoint: String? = nil) {
        self.vendor = vendor
        self.model = model
        self.endpoint = endpoint
    }
}

public struct VoiceSettings: Hashable, Sendable, Codable {
    public enum Recognizer: String, Hashable, Sendable, Codable, CaseIterable {
        /// macOS speech recognition, on this Mac.
        case system
        /// OpenAI turns the recording into text after release, detecting
        /// the language itself; needs an OpenAI API key and the user's
        /// agreement, and falls back to this Mac's recognition without them.
        case openai
    }

    public var recognizer: Recognizer = .system
    /// Language spoken to the app, a BCP 47 code; nil follows the system
    /// language. Affects recognition only, never the interface language.
    public var spokenLanguage: String?
    /// Core Audio device UID; nil uses the system default microphone.
    public var microphoneUID: String?
    public var readAnswersAloud = false
    /// Voice identifier for reading answers; nil picks one by the text's language.
    public var voiceIdentifier: String?
    public var sounds = true

    public init() {}

    enum CodingKeys: String, CodingKey {
        case recognizer, spokenLanguage, microphoneUID, readAnswersAloud, voiceIdentifier, sounds
    }

    // Fields one by one, like the settings themselves: a field missing or
    // unreadable falls back alone.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = VoiceSettings()
        recognizer = (try? c.decodeIfPresent(Recognizer.self, forKey: .recognizer)) ?? d.recognizer
        spokenLanguage = (try? c.decodeIfPresent(String.self, forKey: .spokenLanguage)) ?? nil
        microphoneUID = (try? c.decodeIfPresent(String.self, forKey: .microphoneUID)) ?? nil
        readAnswersAloud = (try? c.decodeIfPresent(Bool.self, forKey: .readAnswersAloud)) ?? d.readAnswersAloud
        voiceIdentifier = (try? c.decodeIfPresent(String.self, forKey: .voiceIdentifier)) ?? nil
        sounds = (try? c.decodeIfPresent(Bool.self, forKey: .sounds)) ?? d.sounds
    }
}

// MARK: - JSON form

extension AppSettings {
    /// The keys this build reads and writes.
    public static let knownKeys: Set<String> = [
        "language", "appearance", "showMenuBarIcon", "islandScreen", "customInstructions", "memoryEnabled", "historyRetention",
        "taskModel", "judgeModel", "liveModel", "consents", "customEndpoints", "agyPath", "voice", "defaultMode",
        "allowTakeover",
        "takeoverSensitivity", "askMeFirst", "judgeDecides", "confirmWaitSeconds", "shareScope", "neverLookApps",
        "otherAIToolsEnabled", "shortcuts", "checkUpdatesAutomatically", "onboardingDone", "fastReplies", "singleModel",
    ]

    /// Reads settings from their JSON object. Never fails: a missing field
    /// keeps its default; a field that does not read keeps its default and
    /// its raw value goes to `preserved`, as do keys this build does not know.
    public init(object: [String: JSONValue]) {
        var r = FieldReader(object: object)
        language = r.read("language", language)
        appearance = r.read("appearance", appearance)
        showMenuBarIcon = r.read("showMenuBarIcon", showMenuBarIcon)
        islandScreen = r.read("islandScreen", islandScreen)
        customInstructions = r.read("customInstructions", customInstructions) {
            $0.count <= Self.customInstructionsLimit
        }
        memoryEnabled = r.read("memoryEnabled", memoryEnabled)
        historyRetention = r.read("historyRetention", historyRetention)
        taskModel = r.read("taskModel", taskModel)
        judgeModel = r.read("judgeModel", judgeModel)
        liveModel = r.read("liveModel", liveModel)
        consents = r.read("consents", consents)
        customEndpoints = r.read("customEndpoints", customEndpoints) { $0.count <= Self.customEndpointLimit }
        agyPath = r.read("agyPath", agyPath) { $0.map { $0.hasPrefix("/") && $0.count <= 1024 } ?? true }
        voice = r.read("voice", voice)
        defaultMode = r.read("defaultMode", defaultMode)
        allowTakeover = r.read("allowTakeover", allowTakeover)
        takeoverSensitivity = r.read("takeoverSensitivity", takeoverSensitivity)
        askMeFirst = r.read("askMeFirst", askMeFirst)
        judgeDecides = r.read("judgeDecides", judgeDecides)
        confirmWaitSeconds = r.read("confirmWaitSeconds", confirmWaitSeconds) { Self.confirmWaitChoices.contains($0) }
        shareScope = r.read("shareScope", shareScope)
        neverLookApps = r.read("neverLookApps", neverLookApps)
        otherAIToolsEnabled = r.read("otherAIToolsEnabled", otherAIToolsEnabled)
        shortcuts = r.read("shortcuts", shortcuts)
        checkUpdatesAutomatically = r.read("checkUpdatesAutomatically", checkUpdatesAutomatically)
        fastReplies = r.read("fastReplies", fastReplies)
        singleModel = r.read("singleModel", singleModel)
        onboardingDone = r.read("onboardingDone", onboardingDone)
        for (key, value) in object where !Self.knownKeys.contains(key) {
            r.preserved[key] = value
        }
        preserved = r.preserved
    }

    /// The known fields as JSON, without `preserved`.
    public var fieldObject: [String: JSONValue] {
        var w = FieldWriter()
        w.write("language", language)
        w.write("appearance", appearance)
        w.write("showMenuBarIcon", showMenuBarIcon)
        w.write("islandScreen", islandScreen)
        w.write("customInstructions", customInstructions)
        w.write("memoryEnabled", memoryEnabled)
        w.write("historyRetention", historyRetention)
        w.write("taskModel", taskModel)
        w.write("judgeModel", judgeModel)
        w.write("liveModel", liveModel)
        w.write("consents", consents)
        w.write("customEndpoints", customEndpoints)
        w.write("agyPath", agyPath)
        w.write("voice", voice)
        w.write("defaultMode", defaultMode)
        w.write("allowTakeover", allowTakeover)
        w.write("takeoverSensitivity", takeoverSensitivity)
        w.write("askMeFirst", askMeFirst)
        w.write("judgeDecides", judgeDecides)
        w.write("confirmWaitSeconds", confirmWaitSeconds)
        w.write("shareScope", shareScope)
        w.write("neverLookApps", neverLookApps)
        w.write("otherAIToolsEnabled", otherAIToolsEnabled)
        w.write("shortcuts", shortcuts)
        w.write("checkUpdatesAutomatically", checkUpdatesAutomatically)
        w.write("fastReplies", fastReplies)
        w.write("singleModel", singleModel)
        w.write("onboardingDone", onboardingDone)
        return w.object
    }

    /// What is stored: the known fields, with `preserved` raw values in
    /// place of the fields that did not read, plus unknown keys.
    public var storedObject: [String: JSONValue] {
        fieldObject.merging(preserved) { _, raw in raw }
    }

    /// Drops preserved raw values of known keys whose value differs between
    /// `old` and `self`: the user chose a new value, which now wins.
    mutating func forgetPreserved(changedSince old: AppSettings) {
        guard !preserved.isEmpty else { return }
        let before = old.fieldObject
        let after = fieldObject
        for key in preserved.keys where Self.knownKeys.contains(key) && before[key] != after[key] {
            preserved[key] = nil
        }
    }
}

/// Reads one field at a time from a JSON object.
private struct FieldReader {
    let object: [String: JSONValue]
    var preserved: [String: JSONValue] = [:]

    mutating func read<T: Decodable>(_ key: String, _ fallback: T, valid: (T) -> Bool = { _ in true }) -> T {
        guard let raw = object[key] else { return fallback }
        if let value = try? raw.decode(T.self), valid(value) { return value }
        preserved[key] = raw
        return fallback
    }
}

/// Writes fields to a JSON object. A nil optional is written as `null`, so
/// "turned off" stays apart from "never set" (absent: the default applies).
private struct FieldWriter {
    var object: [String: JSONValue] = [:]

    mutating func write<T: Encodable>(_ key: String, _ value: T) {
        object[key] = (try? JSONValue(encoding: value)) ?? .null
    }
}
