import Foundation

/// The stored form of the settings and how older forms are read.
///
/// Stored form (one `Data` value in UserDefaults under `defaultsKey`):
///
///     {"version": 1, "settings": { ...fields... }}
///
/// Format history:
/// - version 0: before the versioned value existed, the interface language
///   was a plain string under `legacyLanguageKey`. It is read when there is
///   no versioned value yet.
/// - version 1: the versioned JSON value.
///
/// A later version that renames or restructures a field adds a step to
/// `migrations` (from version N to N+1) and raises `currentVersion`. New
/// fields need no step: a missing field reads as its default.
public struct SettingsCodec: Sendable {
    public static let defaultsKey = "settings"
    /// Where the interface language was kept before the versioned settings.
    public static let legacyLanguageKey = "interfaceLanguage"
    /// A stored value that could not be read at all is copied here once
    /// before it is overwritten, so nothing the user had is silently lost.
    public static let unreadableBackupKey = "settings.unreadable"

    public static let standardVersion = 1

    /// One upgrade step: turns the settings object of version N into version N+1.
    public typealias Migration = @Sendable (inout [String: JSONValue]) -> Void

    public let currentVersion: Int
    /// `migrations[n]` upgrades version n to n+1.
    public let migrations: [Int: Migration]

    public init(currentVersion: Int = SettingsCodec.standardVersion, migrations: [Int: Migration] = [:]) {
        self.currentVersion = currentVersion
        self.migrations = migrations
    }

    /// The result of reading the stored value.
    public struct Decoded: Sendable {
        public var settings: AppSettings
        /// The version the value was written with (0 for the legacy keys,
        /// nil when nothing was stored).
        public var storedVersion: Int?
        /// The value was there but was not a settings value at all.
        public var unreadable: Bool
    }

    /// Reads `data` (the versioned value) or, when there is none, the
    /// legacy language string.
    public func decode(_ data: Data?, legacyLanguage: String?) -> Decoded {
        guard let data else {
            var s = AppSettings()
            guard let legacyLanguage else { return Decoded(settings: s, storedVersion: nil, unreadable: false) }
            s.language = AppLanguage(storedValue: legacyLanguage)
            return Decoded(settings: s, storedVersion: 0, unreadable: false)
        }
        guard let root = (try? JSONValue.decoder.decode(JSONValue.self, from: data))?.objectValue,
            case .number(let n)? = root["version"], n >= 1, n == n.rounded(), n < 1_000_000,
            var object = root["settings"]?.objectValue
        else {
            var s = AppSettings()
            if let legacyLanguage { s.language = AppLanguage(storedValue: legacyLanguage) }
            return Decoded(settings: s, storedVersion: nil, unreadable: true)
        }
        let version = Int(n)
        var v = version
        while v < currentVersion {
            migrations[v]?(&object)
            v += 1
        }
        return Decoded(settings: AppSettings(object: object), storedVersion: version, unreadable: false)
    }

    /// The value to store. Settings read from a newer build keep that
    /// build's version number: their fields mean the same (see
    /// `AppSettings`), and the newer build must not run its upgrade steps
    /// again on them.
    public func encode(_ settings: AppSettings, storedVersion: Int?) -> Data {
        let version = max(currentVersion, storedVersion ?? 0)
        let root: JSONValue = .object([
            "version": .number(Double(version)),
            "settings": .object(settings.storedObject),
        ])
        // Encoding plain JSON values cannot fail.
        return (try? JSONValue.encoder.encode(root)) ?? Data()
    }
}
