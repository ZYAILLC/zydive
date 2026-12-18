import Foundation

/// A kind of content that may go to a model service. The user agrees per
/// vendor, address and set of kinds; a request that would carry a kind the
/// user has not agreed to for that service is not sent.
public enum ConsentCategory: String, Hashable, Sendable, Codable, CaseIterable, Comparable {
    /// What the user asked for, typed or spoken (as text).
    case requestText = "request_text"
    /// Screenshots, with password fields and never-look apps masked.
    case screenshots
    /// Names and values of the current app's controls (never password fields).
    case appText = "app_text"
    /// Custom instructions, memory and notes for the current app.
    case personalContext = "personal_context"
    /// Recorded speech (realtime conversation).
    case voice

    /// What every task round sends to the task model.
    public static let task: Set<ConsentCategory> = [.requestText, .screenshots, .appText, .personalContext]

    public static func < (a: ConsentCategory, b: ConsentCategory) -> Bool {
        allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
    }
}

/// The notice shown before the first request to a service ("what is sent,
/// to whom"). Its version goes up whenever its meaning changes (new wording
/// about where data goes, a category that now covers more); consents given
/// under an older version no longer count, so the user is asked again.
public enum ConsentNotice {
    public static let version = 1
}

/// What a request needs agreed: one vendor at one address, for these kinds
/// of content. A custom address is a different scope from the vendor's
/// standard one.
public struct ConsentScope: Hashable, Sendable {
    public var vendor: String
    public var address: ServiceAddress
    /// Empty for requests that carry no user content (checking a key,
    /// listing models); those still need the vendor and address agreed.
    public var categories: Set<ConsentCategory>

    public init(vendor: String, address: ServiceAddress, categories: Set<ConsentCategory>) {
        self.vendor = vendor
        self.address = address
        self.categories = categories
    }
}

/// The user agreed that these kinds of content may go to this vendor at
/// this address, after reading this version of the notice.
public struct ConsentRecord: Hashable, Sendable, Codable {
    public var vendor: String
    /// The normal form of the base address (`ServiceAddress.normalized`).
    public var address: String
    public var categories: Set<ConsentCategory>
    public var noticeVersion: Int
    public var agreedAt: Date

    public init(
        vendor: String, address: String, categories: Set<ConsentCategory> = [], noticeVersion: Int, agreedAt: Date
    ) {
        self.vendor = vendor
        self.address = address
        self.categories = categories
        self.noticeVersion = noticeVersion
        self.agreedAt = agreedAt
    }

    enum CodingKeys: String, CodingKey {
        case vendor, address, categories, noticeVersion, agreedAt
    }

    /// A record from an older build has no categories: it covers requests
    /// without user content only, so the user is asked before anything else
    /// is sent. Categories this build does not know are left out (the user
    /// is asked again rather than something being sent unagreed).
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        vendor = try c.decode(String.self, forKey: .vendor)
        address = try c.decode(String.self, forKey: .address)
        noticeVersion = try c.decode(Int.self, forKey: .noticeVersion)
        agreedAt = try c.decode(Date.self, forKey: .agreedAt)
        let raw = (try? c.decodeIfPresent([String].self, forKey: .categories)) ?? nil
        categories = Set((raw ?? []).compactMap(ConsentCategory.init(rawValue:)))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(vendor, forKey: .vendor)
        try c.encode(address, forKey: .address)
        // Sorted, so the stored settings are the same for the same consent.
        try c.encode(categories.sorted(), forKey: .categories)
        try c.encode(noticeVersion, forKey: .noticeVersion)
        try c.encode(agreedAt, forKey: .agreedAt)
    }
}
