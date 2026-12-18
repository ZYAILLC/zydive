import AppCore
import Foundation

/// One model vendor as described by its file in `Resources/vendors/<id>.json`.
///
/// The files are data, not code: model names and endpoints change, so the
/// adapters read them from here (and prefer what the vendor's model list
/// says). Every entry starts unverified; an entry is marked verified only
/// after at least one of its models passed the acceptance tasks.
public struct VendorDescriptor: Hashable, Sendable, Codable {
    public var id: String
    public var names: VendorNames
    public var region: VendorRegion
    /// Which wire format the vendor speaks (JSON key `protocol`).
    public var wireProtocol: WireProtocol
    /// Where requests go; nil only for the custom-vendor template, which
    /// becomes a real vendor once the user enters an address (`VendorCatalog.custom`).
    public var baseURL: ServiceAddress?
    public var auth: VendorAuth
    /// Path (below `baseURL`, may carry a query) that lists models; nil when
    /// the vendor has none and the built-in list is used.
    public var modelsEndpoint: String?
    public var visionHint: VisionHint
    public var coordinates: CoordinateHint
    public var thinking: ThinkingHint
    public var limits: VendorLimits
    public var docsURL: URL?
    public var verified: Bool
    /// The day the entry was last checked against the vendor's documentation.
    public var checkedOn: String
    /// Other protocols the user may pick for this entry (custom vendors).
    public var alternativeProtocols: [WireProtocol]

    enum CodingKeys: String, CodingKey {
        case id, names, region, wireProtocol = "protocol", baseURL, auth, modelsEndpoint, visionHint, coordinates,
            thinking, limits, docsURL, verified, checkedOn, alternativeProtocols
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        names = try c.decode(VendorNames.self, forKey: .names)
        region = try c.decode(VendorRegion.self, forKey: .region)
        wireProtocol = try c.decode(WireProtocol.self, forKey: .wireProtocol)
        if let raw = try c.decodeIfPresent(String.self, forKey: .baseURL) {
            do {
                baseURL = try ServiceAddress(raw)
            } catch {
                throw DecodingError.dataCorruptedError(
                    forKey: .baseURL, in: c, debugDescription: "base address refused: \(error.rawValue)")
            }
        } else {
            baseURL = nil
        }
        auth = try c.decode(VendorAuth.self, forKey: .auth)
        modelsEndpoint = try c.decodeIfPresent(String.self, forKey: .modelsEndpoint)
        visionHint = try c.decode(VisionHint.self, forKey: .visionHint)
        coordinates = try c.decode(CoordinateHint.self, forKey: .coordinates)
        thinking = try c.decode(ThinkingHint.self, forKey: .thinking)
        limits = try c.decode(VendorLimits.self, forKey: .limits)
        docsURL = try c.decodeIfPresent(URL.self, forKey: .docsURL)
        verified = try c.decode(Bool.self, forKey: .verified)
        checkedOn = try c.decode(String.self, forKey: .checkedOn)
        alternativeProtocols = try c.decodeIfPresent([WireProtocol].self, forKey: .alternativeProtocols) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(names, forKey: .names)
        try c.encode(region, forKey: .region)
        try c.encode(wireProtocol, forKey: .wireProtocol)
        try c.encode(baseURL?.normalized, forKey: .baseURL)
        try c.encode(auth, forKey: .auth)
        try c.encode(modelsEndpoint, forKey: .modelsEndpoint)
        try c.encode(visionHint, forKey: .visionHint)
        try c.encode(coordinates, forKey: .coordinates)
        try c.encode(thinking, forKey: .thinking)
        try c.encode(limits, forKey: .limits)
        try c.encode(docsURL, forKey: .docsURL)
        try c.encode(verified, forKey: .verified)
        try c.encode(checkedOn, forKey: .checkedOn)
        if !alternativeProtocols.isEmpty { try c.encode(alternativeProtocols, forKey: .alternativeProtocols) }
    }

    /// True for the custom-vendor template (no address yet).
    public var isTemplate: Bool { baseURL == nil }

    /// True when requests stay on this Mac.
    public var isOnThisMac: Bool { baseURL?.isOnThisMac ?? false }
}

/// A vendor's name in each interface language. Product names, so they are
/// data here rather than interface strings.
public struct VendorNames: Hashable, Sendable, Codable {
    public var en: String
    public var zhHans: String

    enum CodingKeys: String, CodingKey {
        case en, zhHans = "zh-Hans"
    }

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

public enum VendorRegion: String, Hashable, Sendable, Codable {
    /// One worldwide service.
    case global
    /// The mainland China service of a vendor that has two; a key works in one only.
    case cn
    /// The international service of a vendor that has two.
    case intl
    /// A server on this Mac.
    case local
    /// An address the user entered.
    case custom
}

/// The four wire formats.
public enum WireProtocol: String, Hashable, Sendable, Codable {
    /// OpenAI Responses (`/responses`).
    case responses
    /// OpenAI-compatible chat completions (`/chat/completions`).
    case chatCompletions
    /// Anthropic Messages (`/messages`).
    case anthropicMessages
    /// Gemini `:streamGenerateContent?alt=sse`.
    case geminiGenerateContent
}

/// How the key goes with a request. Only the provider transport applies it.
public struct VendorAuth: Hashable, Sendable, Codable {
    public enum Scheme: String, Hashable, Sendable, Codable {
        /// `Authorization: Bearer <key>`.
        case bearer
        /// `x-api-key: <key>`.
        case xAPIKey = "x-api-key"
        /// `x-goog-api-key: <key>`.
        case xGoogAPIKey = "x-goog-api-key"
        /// No key (local servers).
        case none
    }

    public var scheme: Scheme
    /// False when the vendor works without a key (a local server that may
    /// or may not have one set).
    public var required: Bool

    public init(scheme: Scheme, required: Bool) {
        self.scheme = scheme
        self.required = required
    }
}

/// How to tell which models can see images.
public struct VisionHint: Hashable, Sendable, Codable {
    public enum Source: String, Hashable, Sendable, Codable {
        /// The model list says it (for example by listing only such models).
        case modelList
        /// A field of each model in the model list (`field`).
        case modelField
        /// Only the built-in list (`models`) is known.
        case knownModels
        /// Whatever is installed on the local server; try and see.
        case installed
        /// The user ticks "can see images".
        case user
    }

    public var source: Source
    /// For `modelField`: the field's path, for example `capabilities.vision`.
    public var field: String?
    /// Models known to see images, used when the list cannot be read.
    public var models: [String]
}

/// Which coordinate space a vendor's models answer in.
public struct CoordinateHint: Hashable, Sendable, Codable {
    public enum Space: String, Hashable, Sendable, Codable {
        /// Pixels of the image sent.
        case pixels
        /// 0–1000 on both axes.
        case normalized1000
        /// 0–999 on both axes.
        case normalized999
        /// Unknown until measured with the calibration image.
        case measure
        /// Whatever the model behind a router or local server does.
        case followsModel
        /// Calibrated on first use (models the user adds).
        case calibrate
    }

    public var space: Space
    /// Per-model exceptions, by model-name prefix (the longest prefix wins).
    public var byModelPrefix: [String: Space]
    /// True once a calibration run confirmed `space`.
    public var measured: Bool

    /// The space for `model`.
    public func space(for model: String) -> Space {
        let match = byModelPrefix.keys.filter { model.hasPrefix($0) }.max { $0.count < $1.count }
        return match.flatMap { byModelPrefix[$0] } ?? space
    }
}

/// The lowest thinking setting, as request-body fields to merge in.
public struct ThinkingHint: Hashable, Sendable, Codable {
    /// Body fields for the lowest setting; nil when it depends on the model
    /// in a way not written down here (see `note`).
    public var minimum: JSONValue?
    /// Per-model overrides of `minimum`, by model-name prefix (the longest wins).
    public var byModelPrefix: [String: JSONValue]
    /// False when thinking cannot be turned off, only lowered; nil when unknown.
    public var canDisable: Bool?
    /// What is unclear, in English, for whoever verifies the entry.
    public var note: String?

    /// The body fields for `model`.
    public func minimum(for model: String) -> JSONValue? {
        let match = byModelPrefix.keys.filter { model.hasPrefix($0) }.max { $0.count < $1.count }
        return match.flatMap { byModelPrefix[$0] } ?? minimum
    }
}

/// Limits and quirks that change what a request may contain.
public struct VendorLimits: Hashable, Sendable, Codable {
    /// Whether image web addresses are accepted; images always go as base64
    /// data URIs anyway, so this only records the vendor's limit.
    public var imageURLs: Bool
    /// Whether the base64 image needs the `data:image/...;base64,` prefix;
    /// nil when the documentation disagrees with itself (measure it).
    public var dataURIPrefix: Bool?
    /// Most tokens one image may use; nil when not documented.
    public var maxImageTokens: Int?
    /// False when the vendor asks for requests without `tools`.
    public var tools: Bool
}
