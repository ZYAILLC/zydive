import Foundation

/// The answer to "may this go there?".
public enum ConsentCheck: Hashable, Sendable {
    case granted
    /// Not agreed (yet): ask the user with the notice for `missing`.
    case needed(ConsentNeed)

    public var isGranted: Bool { self == .granted }
}

public struct ConsentNeed: Hashable, Sendable {
    public enum Reason: String, Hashable, Sendable {
        /// Nothing agreed for this vendor at this address.
        case never
        /// Agreed under an older notice.
        case outdatedNotice = "outdated_notice"
        /// Agreed, but not for every kind of content this request carries.
        case newCategories = "new_categories"
    }

    public var reason: Reason
    /// The kinds of content to ask about. For `never` and `outdatedNotice`
    /// all the request carries; for `newCategories` only the new ones.
    public var missing: Set<ConsentCategory>

    public init(reason: Reason, missing: Set<ConsentCategory>) {
        self.reason = reason
        self.missing = missing
    }
}

/// Answers consent questions. The provider transport asks one before every
/// request it sends.
public protocol ConsentChecking: Sendable {
    func check(_ scope: ConsentScope) -> ConsentCheck
}

/// The consent rules over a list of records. Pure, so the rules are tested
/// apart from where the records are kept.
public enum ConsentBook {
    /// Granted only when a record for exactly this vendor and normalized
    /// address was given under the current notice (or a newer one) and
    /// covers every category of the scope.
    public static func check(
        _ scope: ConsentScope, in records: [ConsentRecord], noticeVersion: Int = ConsentNotice.version
    ) -> ConsentCheck {
        let address = scope.address.normalized
        let matching = records.filter { $0.vendor == scope.vendor && $0.address == address }
        guard !matching.isEmpty else {
            return .needed(ConsentNeed(reason: .never, missing: scope.categories))
        }
        let current = matching.filter { $0.noticeVersion >= noticeVersion }
        guard !current.isEmpty else {
            return .needed(ConsentNeed(reason: .outdatedNotice, missing: scope.categories))
        }
        let agreed = current.reduce(into: Set<ConsentCategory>()) { $0.formUnion($1.categories) }
        let missing = scope.categories.subtracting(agreed)
        guard missing.isEmpty else { return .needed(ConsentNeed(reason: .newCategories, missing: missing)) }
        return .granted
    }

    /// The records after the user agreed to `scope` under `noticeVersion`.
    /// A current record for the same vendor and address gains the new
    /// categories; an outdated one is replaced, because its categories were
    /// agreed under a notice that no longer applies and were not shown again.
    public static func granting(
        _ scope: ConsentScope, to records: [ConsentRecord], at date: Date, noticeVersion: Int = ConsentNotice.version
    ) -> [ConsentRecord] {
        let address = scope.address.normalized
        var kept: Set<ConsentCategory> = []
        var out: [ConsentRecord] = []
        for record in records {
            if record.vendor == scope.vendor && record.address == address {
                if record.noticeVersion >= noticeVersion { kept.formUnion(record.categories) }
            } else {
                out.append(record)
            }
        }
        out.append(
            ConsentRecord(
                vendor: scope.vendor, address: address, categories: kept.union(scope.categories),
                noticeVersion: noticeVersion, agreedAt: date))
        return out
    }

    /// The records without any for `vendor` (at `address`, when given).
    public static func revoking(vendor: String, address: ServiceAddress? = nil, from records: [ConsentRecord])
        -> [ConsentRecord]
    {
        records.filter { r in r.vendor != vendor || (address.map { r.address != $0.normalized } ?? false) }
    }
}

/// Consents kept in the settings (`AppSettings.consents`), so they survive
/// restarts and go with "Delete all local data".
public struct ConsentStore: ConsentChecking {
    public let settings: SettingsStore
    public let noticeVersion: Int
    private let now: @Sendable () -> Date

    public init(
        settings: SettingsStore, noticeVersion: Int = ConsentNotice.version,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.settings = settings
        self.noticeVersion = noticeVersion
        self.now = now
    }

    public func check(_ scope: ConsentScope) -> ConsentCheck {
        ConsentBook.check(scope, in: settings.current.consents, noticeVersion: noticeVersion)
    }

    /// Records that the user agreed to `scope`. Call only from the user's own
    /// answer to the notice.
    @discardableResult
    public func grant(_ scope: ConsentScope) -> [ConsentRecord] {
        let date = now()
        return settings.update { s in
            s.consents = ConsentBook.granting(scope, to: s.consents, at: date, noticeVersion: noticeVersion)
        }.consents
    }

    /// Withdraws the consent for `vendor` (at `address`, when given). Requests
    /// to it stop at the next send.
    public func revoke(vendor: String, address: ServiceAddress? = nil) {
        settings.update { s in s.consents = ConsentBook.revoking(vendor: vendor, address: address, from: s.consents) }
    }

    public var records: [ConsentRecord] { settings.current.consents }
}
