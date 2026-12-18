import Foundation

/// Where settings are kept. The app uses `UserDefaultsSettingsBackend`;
/// tests and previews use `MemorySettingsBackend`.
public protocol SettingsBackend: Sendable {
    func data(forKey key: String) -> Data?
    func string(forKey key: String) -> String?
    /// Stores `data`, or removes the key when nil.
    func set(_ data: Data?, forKey key: String)
}

/// Settings in a `UserDefaults` domain (the app's standard one by default).
public struct UserDefaultsSettingsBackend: SettingsBackend, @unchecked Sendable {
    // @unchecked: UserDefaults is documented thread-safe.
    public let defaults: UserDefaults

    public init(_ defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func data(forKey key: String) -> Data? { defaults.data(forKey: key) }
    public func string(forKey key: String) -> String? { defaults.string(forKey: key) }
    public func set(_ data: Data?, forKey key: String) {
        if let data { defaults.set(data, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
}

/// Settings in memory, for tests and previews.
public final class MemorySettingsBackend: SettingsBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Any]

    /// `values`: `Data` and `String` values by key, as UserDefaults would hold them.
    public init(_ values: [String: any Sendable] = [:]) {
        self.values = values
    }

    public func data(forKey key: String) -> Data? { lock.withLock { values[key] as? Data } }
    public func string(forKey key: String) -> String? { lock.withLock { values[key] as? String } }
    public func set(_ data: Data?, forKey key: String) { lock.withLock { values[key] = data } }
    /// Sets a plain string, as older builds stored some settings.
    public func setString(_ string: String?, forKey key: String) { lock.withLock { values[key] = string } }
    /// The keys that hold a value.
    public var keys: Set<String> { lock.withLock { Set(values.keys) } }
}

/// The user's settings: read once at start, changed through `update`, saved
/// at once (no save button), and announced to every `changes()` listener.
///
/// Thread-safe; reads are cheap (`current` copies a value).
public final class SettingsStore: @unchecked Sendable {
    // @unchecked: all mutable state is behind `lock`.

    /// How the settings were found at start, for the local log.
    public struct LoadReport: Hashable, Sendable {
        public enum Source: String, Hashable, Sendable {
            /// Nothing stored: the defaults.
            case defaults
            /// Only the pre-versioned keys were there.
            case legacy
            /// The versioned value.
            case stored
            /// A stored value that was not settings at all; defaults are
            /// used and the value was copied to the backup key.
            case unreadable
        }
        public var source: Source
        public var storedVersion: Int?
        /// How many fields were kept raw (unknown keys, or values this
        /// build could not read).
        public var preservedCount: Int
    }

    private let backend: any SettingsBackend
    private let codec: SettingsCodec
    private let lock = NSLock()
    private var settings: AppSettings
    private var storedVersion: Int?
    private var listeners: [UUID: AsyncStream<AppSettings>.Continuation] = [:]
    public let loadReport: LoadReport

    public init(backend: any SettingsBackend = UserDefaultsSettingsBackend(), codec: SettingsCodec = SettingsCodec()) {
        self.backend = backend
        self.codec = codec
        let data = backend.data(forKey: SettingsCodec.defaultsKey)
        let decoded = codec.decode(data, legacyLanguage: backend.string(forKey: SettingsCodec.legacyLanguageKey))
        settings = decoded.settings
        storedVersion = decoded.storedVersion
        let source: LoadReport.Source =
            decoded.unreadable ? .unreadable : decoded.storedVersion == nil ? .defaults
            : decoded.storedVersion == 0 ? .legacy : .stored
        if decoded.unreadable, let data, backend.data(forKey: SettingsCodec.unreadableBackupKey) == nil {
            backend.set(data, forKey: SettingsCodec.unreadableBackupKey)
        }
        loadReport = LoadReport(
            source: source, storedVersion: decoded.storedVersion, preservedCount: decoded.settings.preserved.count)
    }

    deinit {
        for c in listeners.values { c.finish() }
    }

    /// The settings now.
    public var current: AppSettings { lock.withLock { settings } }

    /// Changes the settings and saves them. Returns the new settings.
    /// Listeners hear about it only when something changed.
    @discardableResult
    public func update(_ change: (inout AppSettings) -> Void) -> AppSettings {
        let (new, changed, listeners) = lock.withLock { () -> (AppSettings, Bool, [AsyncStream<AppSettings>.Continuation]) in
            let old = settings
            var next = settings
            change(&next)
            next.normalize()
            next.forgetPreserved(changedSince: old)
            guard next != old else { return (old, false, []) }
            settings = next
            backend.set(codec.encode(next, storedVersion: storedVersion), forKey: SettingsCodec.defaultsKey)
            return (next, true, Array(self.listeners.values))
        }
        if changed { for c in listeners { c.yield(new) } }
        return new
    }

    /// The settings after every change, starting with the current ones.
    public func changes() -> AsyncStream<AppSettings> {
        let (stream, continuation) = AsyncStream<AppSettings>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        lock.withLock {
            listeners[id] = continuation
            continuation.yield(settings)
        }
        continuation.onTermination = { [weak self] _ in
            self?.lock.withLock { _ = self?.listeners.removeValue(forKey: id) }
        }
        return stream
    }

    /// Back to the defaults: removes the stored value, the legacy key and
    /// the backup ("Delete all local data").
    public func eraseAll() {
        let listeners = lock.withLock { () -> [AsyncStream<AppSettings>.Continuation] in
            settings = AppSettings()
            storedVersion = nil
            for key in [SettingsCodec.defaultsKey, SettingsCodec.legacyLanguageKey, SettingsCodec.unreadableBackupKey] {
                backend.set(nil, forKey: key)
            }
            return Array(self.listeners.values)
        }
        let now = current
        for c in listeners { c.yield(now) }
    }
}

extension AppSettings {
    /// Brings values set in code into range, the same way reading does.
    mutating func normalize() {
        if customInstructions.count > Self.customInstructionsLimit {
            customInstructions = String(customInstructions.prefix(Self.customInstructionsLimit))
        }
        if !Self.confirmWaitChoices.contains(confirmWaitSeconds) {
            confirmWaitSeconds = Self.confirmWaitChoices.min { abs($0 - confirmWaitSeconds) < abs($1 - confirmWaitSeconds) } ?? 30
        }
    }
}
