import AppCore
import Foundation
import Security

/// Where the provider transport gets the key or token for a vendor, at the
/// moment it sends. `KeychainStore` for API keys; a signed-in account can
/// provide its own (refreshing tokens as needed).
public protocol CredentialSource: Sendable {
    /// The credential for `vendor`; nil when none is saved.
    func credential(for vendor: String) async throws -> Secret?
}

/// A keychain call failed. Carries the status code only, never a value.
public enum KeychainError: Error, Hashable, Sendable, CustomStringConvertible {
    /// A Security framework status other than success or "not found".
    case status(Int32)
    /// The stored item was not a key this app wrote.
    case unreadableItem
    /// The vendor id cannot name a keychain item.
    case invalidVendor

    public var description: String {
        switch self {
        case .status(let s): "keychain status \(s)"
        case .unreadableItem: "keychain item unreadable"
        case .invalidVendor: "invalid vendor id"
        }
    }
}

/// API keys in the login keychain, one generic-password item per vendor
/// (service `<Brand.keychainServicePrefix>.api-key`, account = vendor id).
///
/// - Items are not synchronizable (`kSecAttrSynchronizable` false): keys
///   stay on this Mac.
/// - `kSecAttrAccessible` is not set: on macOS it applies only to the
///   data-protection keychain, which needs extra signing setup; items go to
///   the login keychain.
/// - The last four characters are kept in the item's generic attribute, so
///   showing them never reads the key itself.
/// - Nothing here logs; errors carry status codes only.
public struct KeychainStore: CredentialSource {
    public static let apiKeyService = Brand.keychainServicePrefix + ".api-key"

    public let service: String
    let calls: any KeychainCalls

    public init(service: String = KeychainStore.apiKeyService) {
        self.init(service: service, calls: SystemKeychainCalls())
    }

    init(service: String, calls: any KeychainCalls) {
        self.service = service
        self.calls = calls
    }

    /// Saves (or replaces) the key for `vendor`.
    public func save(_ secret: Secret, for vendor: String) throws(KeychainError) {
        let query = try itemQuery(vendor)
        let changes: [String: Any] = [
            kSecValueData as String: Data(secret.unprotectedValue.utf8),
            kSecAttrGeneric as String: Data((secret.hint.lastFour ?? "").utf8),
            kSecAttrLabel as String: "\(Brand.appName) API key: \(vendor)",
        ]
        let status = calls.update(query, changes)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw .status(status) }
        let added = calls.add(query.merging(changes) { _, new in new })
        guard added == errSecSuccess else { throw .status(added) }
    }

    /// What may be shown of the saved key (its last four characters); nil
    /// when no key is saved. Reads attributes only, never the key.
    public func hint(for vendor: String) throws(KeychainError) -> KeyHint? {
        var query = try itemQuery(vendor)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let (status, result) = calls.copy(query)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw .status(status) }
        guard let attributes = result as? [String: Any] else { throw .unreadableItem }
        return Self.hint(from: attributes)
    }

    /// Every vendor with a saved key, with what may be shown of it.
    public func savedKeys() throws(KeychainError) -> [String: KeyHint] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: false,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        let (status, result) = calls.copy(query)
        if status == errSecItemNotFound { return [:] }
        guard status == errSecSuccess else { throw .status(status) }
        guard let items = result as? [[String: Any]] else { throw .unreadableItem }
        var out: [String: KeyHint] = [:]
        for item in items {
            guard let account = item[kSecAttrAccount as String] as? String else { continue }
            out[account] = Self.hint(from: item)
        }
        return out
    }

    /// Deletes the key for `vendor`; nothing happens when none is saved.
    public func remove(vendor: String) throws(KeychainError) {
        let status = calls.delete(try itemQuery(vendor))
        guard status == errSecSuccess || status == errSecItemNotFound else { throw .status(status) }
    }

    /// The saved key, for the provider transport only.
    public func credential(for vendor: String) async throws -> Secret? {
        try secret(for: vendor)
    }

    func secret(for vendor: String) throws(KeychainError) -> Secret? {
        var query = try itemQuery(vendor)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let (status, result) = calls.copy(query)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw .status(status) }
        guard let data = result as? Data, let text = String(data: data, encoding: .utf8),
            let secret = try? Secret(text)
        else { throw .unreadableItem }
        return secret
    }

    /// The query that names exactly one item: this service, this vendor,
    /// not synchronizable.
    private func itemQuery(_ vendor: String) throws(KeychainError) -> [String: Any] {
        guard Self.isValidVendor(vendor) else { throw .invalidVendor }
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: vendor,
            kSecAttrSynchronizable as String: false,
        ]
    }

    static func isValidVendor(_ vendor: String) -> Bool {
        !vendor.isEmpty && vendor.utf8.count <= 64
            && vendor.utf8.allSatisfy {
                ($0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "z")) || ($0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9"))
                    || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "_") || $0 == UInt8(ascii: ".")
            }
    }

    private static func hint(from attributes: [String: Any]) -> KeyHint {
        let data = attributes[kSecAttrGeneric as String] as? Data
        return KeyHint(lastFour: data.flatMap { String(data: $0, encoding: .utf8) })
    }
}

/// The four Security framework calls the store makes, so tests can check
/// the exact queries without touching the user's keychain.
protocol KeychainCalls: Sendable {
    func add(_ attributes: [String: Any]) -> OSStatus
    func update(_ query: [String: Any], _ changes: [String: Any]) -> OSStatus
    func copy(_ query: [String: Any]) -> (OSStatus, AnyObject?)
    func delete(_ query: [String: Any]) -> OSStatus
}

struct SystemKeychainCalls: KeychainCalls {
    func add(_ attributes: [String: Any]) -> OSStatus {
        SecItemAdd(attributes as CFDictionary, nil)
    }

    func update(_ query: [String: Any], _ changes: [String: Any]) -> OSStatus {
        SecItemUpdate(query as CFDictionary, changes as CFDictionary)
    }

    func copy(_ query: [String: Any]) -> (OSStatus, AnyObject?) {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result)
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        SecItemDelete(query as CFDictionary)
    }
}
