import Foundation
import Security

/// The stored sign-in for one ChatGPT account registration.
/// Field names follow the official credential-record example.
public struct CredentialRecord: Codable, Sendable, Equatable {
    public var email: String?
    public var issuer: String
    public var subject: String?
    public var client_id: String
    public var ext_agent_host_id: String
    public var id_token: String?
    public var access_token: String?
    public var refresh_token: String?
    public var token_type: String?
    public var expires_in: Int?
    public var scopes: [String]
    public var saved_at: Date
    public var plan_usage_enabled: Bool
    /// From the token response; refreshing earlier may be refused.
    public var earliest_refresh_at: Date?

    public var hasTokens: Bool { access_token != nil && refresh_token != nil }
    public var expiresAt: Date? { expires_in.map { saved_at.addingTimeInterval(TimeInterval($0)) } }

    /// Clears tokens but keeps the client registration and host id.
    public mutating func clearTokens() {
        id_token = nil
        access_token = nil
        refresh_token = nil
        token_type = nil
        expires_in = nil
        scopes = []
        plan_usage_enabled = false
        earliest_refresh_at = nil
        saved_at = Date()
    }
}

public enum KeychainError: Error, CustomStringConvertible {
    case status(OSStatus)
    public var description: String {
        if case .status(let s) = self { return "keychain_error(\(s))" }
        return "keychain_error"
    }
}

/// Generic-password items in the login keychain, never synchronizable.
/// `kSecAttrAccessible` is deliberately not set: these items live in the
/// file-based login keychain (no `kSecUseDataProtectionKeychain`), where that
/// attribute has no effect; access follows the keychain's lock state and the
/// item's ACL instead.
public struct Keychain: Sendable {
    public let service: String
    public static let hostAccount = "ext_agent_host_id"
    public static let recordAccount = "registration"

    public init(service: String) { self.service = service }

    private func baseQuery(_ account: String) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecAttrSynchronizable: kCFBooleanFalse as Any,
        ]
    }

    public func read(_ account: String) throws -> Data? {
        var q = baseQuery(account)
        q[kSecReturnData] = true
        q[kSecMatchLimit] = kSecMatchLimitOne
        var out: CFTypeRef?
        let st = SecItemCopyMatching(q as CFDictionary, &out)
        if st == errSecItemNotFound { return nil }
        guard st == errSecSuccess else { throw KeychainError.status(st) }
        return out as? Data
    }

    /// Writes the whole item in one call (update, or add if missing).
    public func write(_ account: String, _ data: Data) throws {
        let q = baseQuery(account)
        let st = SecItemUpdate(q as CFDictionary, [kSecValueData: data] as CFDictionary)
        if st == errSecItemNotFound {
            var add = q
            add[kSecValueData] = data
            add[kSecAttrLabel] = "ZyDive dev spike (\(account))"
            let st2 = SecItemAdd(add as CFDictionary, nil)
            guard st2 == errSecSuccess else { throw KeychainError.status(st2) }
        } else if st != errSecSuccess {
            throw KeychainError.status(st)
        }
    }

    public func delete(_ account: String) throws {
        let st = SecItemDelete(baseQuery(account) as CFDictionary)
        guard st == errSecSuccess || st == errSecItemNotFound else { throw KeychainError.status(st) }
    }

    // MARK: typed helpers

    public func hostID() throws -> String {
        if let d = try read(Self.hostAccount), let s = String(data: d, encoding: .utf8), s.hasPrefix("urn:uuid:") {
            return s
        }
        let id = "urn:uuid:" + UUID().uuidString.lowercased()
        try write(Self.hostAccount, Data(id.utf8))
        return id
    }

    public func loadRecord() throws -> CredentialRecord? {
        guard let d = try read(Self.recordAccount) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try dec.decode(CredentialRecord.self, from: d)
    }

    public func saveRecord(_ r: CredentialRecord) throws {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try write(Self.recordAccount, try enc.encode(r))
    }

    /// Removes everything this service stored, host id included.
    public func reset() throws {
        try delete(Self.recordAccount)
        try delete(Self.hostAccount)
    }
}
