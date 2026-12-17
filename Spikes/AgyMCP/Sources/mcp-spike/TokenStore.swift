import Foundation
import Security

/// One-time session token kept only in the login Keychain.
///
/// The MCP config file that agy reads gets a *reference* (`kc:<uuid>`), never
/// the secret. The secret is created and read by this binary only, so the
/// Keychain ACL (which trusts the creating app) lets us read it back without a
/// prompt, while other processes would trigger a user prompt. The reference is
/// deleted when the run ends, which makes it one-time.
enum TokenStore {
    static let baseService = "ai.zydive.spike.agy-session"
    /// `baseService`, or `baseService.<suffix>` when `ZYDIVE_SPIKE_KEYCHAIN_SUFFIX`
    /// is set. Tests set a per-run suffix so concurrent runs never see each
    /// other's tokens; the suffix can only narrow the name, never leave the
    /// spike's own namespace.
    static let service: String = {
        let suffix = ProcessInfo.processInfo.environment["ZYDIVE_SPIKE_KEYCHAIN_SUFFIX"] ?? ""
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        guard !suffix.isEmpty, suffix.count <= 64, suffix.allSatisfy(allowed.contains) else { return baseService }
        return baseService + "." + suffix
    }()
    static let prefix = "kc:"

    enum Status: String { case ok, missing, invalid, expired, keychainError = "keychain_error" }

    /// Creates a token and returns its reference. The secret never leaves this function.
    static func create(ttlSeconds: Int) -> Result<String, Error> {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            return .failure(NSError(domain: "TokenStore", code: 1))
        }
        let account = UUID().uuidString.lowercased()
        let expires = Int(Date().timeIntervalSince1970) + max(60, ttlSeconds)
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecAttrLabel: "ZyDive spike one-time agy session token",
            kSecAttrComment: "expires=\(expires)",
            kSecValueData: Data(bytes),
        ]
        let st = SecItemAdd(query as CFDictionary, nil)
        guard st == errSecSuccess else {
            return .failure(NSError(domain: NSOSStatusErrorDomain, code: Int(st)))
        }
        return .success(prefix + account)
    }

    static func delete(reference: String) -> Bool {
        guard let account = account(from: reference) else { return false }
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        let st = SecItemDelete(query as CFDictionary)
        return st == errSecSuccess || st == errSecItemNotFound
    }

    /// Checks that the reference resolves to a live secret. The secret is read
    /// into memory only to confirm it exists; it is never logged or returned.
    static func check(reference: String?) -> Status {
        guard let reference, !reference.isEmpty else { return .missing }
        guard let account = account(from: reference) else { return .invalid }
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecReturnAttributes: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        let st = SecItemCopyMatching(query as CFDictionary, &out)
        if st == errSecItemNotFound { return .invalid }
        guard st == errSecSuccess, let dict = out as? [CFString: Any] else { return .keychainError }
        guard let data = dict[kSecValueData] as? Data, data.count == 32 else { return .invalid }
        if let comment = dict[kSecAttrComment] as? String, comment.hasPrefix("expires="),
           let exp = Int(comment.dropFirst("expires=".count)),
           exp < Int(Date().timeIntervalSince1970) {
            return .expired
        }
        return .ok
    }

    private static func account(from reference: String) -> String? {
        guard reference.hasPrefix(prefix) else { return nil }
        let acc = String(reference.dropFirst(prefix.count))
        guard UUID(uuidString: acc) != nil else { return nil }
        return acc
    }
}
