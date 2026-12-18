import AppCore
import Foundation
import Security

/// Access token digests in the login keychain: one generic-password item
/// per token (service `<Brand.keychainServicePrefix>.mcp-token`, account =
/// the token's id). The item's data is the JSON of `StoredAccessToken`:
/// the name, the date and the SHA-256 digest; the token itself is never
/// stored anywhere. Items are not synchronizable.
public struct KeychainTokenVault: AccessTokenVault {
    public static let service = Brand.keychainServicePrefix + ".mcp-token"

    let service: String
    let calls: any TokenKeychainCalls

    public init() {
        self.init(service: Self.service, calls: SystemTokenKeychainCalls())
    }

    init(service: String, calls: any TokenKeychainCalls) {
        self.service = service
        self.calls = calls
    }

    public enum Failure: Error, Hashable, Sendable {
        case status(Int32)
        case unreadable
    }

    public func load() throws -> [StoredAccessToken] {
        var query = base()
        query[kSecReturnData as String] = true
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        let (status, result) = calls.copy(query)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw Failure.status(status) }
        guard let items = result as? [[String: Any]] else { throw Failure.unreadable }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return items.compactMap { item in
            guard let data = item[kSecValueData as String] as? Data,
                let token = try? decoder.decode(StoredAccessToken.self, from: data),
                token.digest.count == 32, token.info.id == item[kSecAttrAccount as String] as? String
            else { return nil }
            return token
        }
    }

    public func save(_ token: StoredAccessToken) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = .sortedKeys
        var item = base()
        item[kSecAttrAccount as String] = token.info.id
        item[kSecValueData as String] = try encoder.encode(token)
        item[kSecAttrLabel as String] = "\(Brand.appName) access for other AI tools"
        let status = calls.add(item)
        guard status == errSecSuccess else { throw Failure.status(status) }
    }

    public func delete(id: String) throws {
        var query = base()
        query[kSecAttrAccount as String] = id
        let status = calls.delete(query)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.status(status) }
    }

    private func base() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: false,
        ]
    }
}

/// The keychain calls the vault makes, so tests can check the queries
/// without touching the user's keychain.
protocol TokenKeychainCalls: Sendable {
    func add(_ attributes: [String: Any]) -> OSStatus
    func copy(_ query: [String: Any]) -> (OSStatus, AnyObject?)
    func delete(_ query: [String: Any]) -> OSStatus
}

struct SystemTokenKeychainCalls: TokenKeychainCalls {
    func add(_ attributes: [String: Any]) -> OSStatus { SecItemAdd(attributes as CFDictionary, nil) }

    func copy(_ query: [String: Any]) -> (OSStatus, AnyObject?) {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result)
    }

    func delete(_ query: [String: Any]) -> OSStatus { SecItemDelete(query as CFDictionary) }
}
