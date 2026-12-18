import CryptoKit
import Foundation
import Security

/// One access token as the user sees it in Settings: its name and when it
/// was made. The token itself is shown once, when it is made, and never
/// again; only its SHA-256 digest is kept.
public struct AccessTokenInfo: Hashable, Sendable, Codable, Identifiable {
    /// Lowercase UUID.
    public let id: String
    /// The name the user gave it ("Claude Code"). Shown in the island as the
    /// tool that operates; it comes from the user, never from the tool.
    public let label: String
    public let createdAt: Date

    public init(id: String, label: String, createdAt: Date) {
        self.id = id
        self.label = label
        self.createdAt = createdAt
    }
}

/// What the vault keeps per token: the info and the digest of the token.
public struct StoredAccessToken: Hashable, Sendable, Codable {
    public let info: AccessTokenInfo
    /// SHA-256 of the token's UTF-8 bytes.
    public let digest: Data

    public init(info: AccessTokenInfo, digest: Data) {
        self.info = info
        self.digest = digest
    }
}

/// Where tokens are kept. The app uses the keychain (`KeychainTokenVault`);
/// tests keep them in memory.
public protocol AccessTokenVault: Sendable {
    func load() throws -> [StoredAccessToken]
    func save(_ token: StoredAccessToken) throws
    func delete(id: String) throws
}

public enum AccessTokenError: Error, Hashable, Sendable {
    /// The name is empty or too long after cleaning.
    case invalidLabel
    /// No random bytes could be had.
    case randomUnavailable
    /// The vault failed; carries no value.
    case vault
}

/// The access tokens other AI tools present through the helper.
///
/// - A token is `zyd_` followed by 43 base64url characters (32 random bytes).
/// - Only its SHA-256 digest is stored; a presented token is hashed and
///   compared in constant time with every stored digest.
/// - Revoking deletes the digest: the token is refused from then on, also
///   on connections that are already open (each request checks again).
public actor AccessTokens {
    public static let prefix = "zyd_"
    /// Longest token name, in characters.
    public static let maxLabel = 40

    private let vault: any AccessTokenVault
    private var tokens: [StoredAccessToken]?
    private let now: @Sendable () -> Date

    public init(vault: any AccessTokenVault, now: @escaping @Sendable () -> Date = { Date() }) {
        self.vault = vault
        self.now = now
    }

    /// Makes a token named `label`. Returns its info and the token, which
    /// the caller shows to the user once and then forgets.
    public func issue(label: String) throws(AccessTokenError) -> (info: AccessTokenInfo, token: String) {
        let name = Self.cleanLabel(label)
        guard !name.isEmpty, name.count <= Self.maxLabel else { throw .invalidLabel }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw .randomUnavailable
        }
        let token = Self.prefix + Self.base64URL(Data(bytes))
        let info = AccessTokenInfo(id: UUID().uuidString.lowercased(), label: name, createdAt: now())
        let stored = StoredAccessToken(info: info, digest: Self.digest(token))
        var all = try loaded()
        do {
            try vault.save(stored)
        } catch {
            throw .vault
        }
        all.append(stored)
        tokens = all
        return (info, token)
    }

    /// Every token, oldest first.
    public func list() throws(AccessTokenError) -> [AccessTokenInfo] {
        try loaded().map(\.info).sorted { $0.createdAt < $1.createdAt }
    }

    /// Deletes a token; nothing happens when it does not exist.
    public func revoke(id: String) throws(AccessTokenError) {
        var all = try loaded()
        do {
            try vault.delete(id: id)
        } catch {
            throw .vault
        }
        all.removeAll { $0.info.id == id }
        tokens = all
    }

    /// The token's info when `presented` is a live token; nil otherwise.
    public func verify(_ presented: String?) -> AccessTokenInfo? {
        guard let presented, Self.looksLikeToken(presented), let all = try? loaded() else { return nil }
        let d = Self.digest(presented)
        var match: AccessTokenInfo?
        // Every digest is compared, so the time taken says nothing about
        // which one matched or how much of it.
        for t in all where Self.constantTimeEqual(t.digest, d) { match = t.info }
        return match
    }

    /// Whether the token with this id still exists.
    public func isLive(id: String) -> Bool {
        (try? loaded())?.contains { $0.info.id == id } ?? false
    }

    /// Reads the vault again (another window changed it).
    public func reload() {
        tokens = nil
    }

    private func loaded() throws(AccessTokenError) -> [StoredAccessToken] {
        if let tokens { return tokens }
        do {
            let all = try vault.load()
            tokens = all
            return all
        } catch {
            throw .vault
        }
    }

    // MARK: helpers

    static func digest(_ token: String) -> Data {
        Data(SHA256.hash(data: Data(token.utf8)))
    }

    static func looksLikeToken(_ s: String) -> Bool {
        s.hasPrefix(prefix) && s.utf8.count == prefix.utf8.count + 43
            && s.utf8.dropFirst(prefix.utf8.count).allSatisfy { c in
                (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x2D || c == 0x5F
            }
    }

    static func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(a, b) { diff |= x ^ y }
        return diff == 0
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// One line, no control or format characters, spaces collapsed.
    static func cleanLabel(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        var space = false
        for c in text.unicodeScalars {
            let category = c.properties.generalCategory
            if category == .control || category == .format || category == .lineSeparator
                || category == .paragraphSeparator || c.properties.isWhitespace
            {
                space = !out.isEmpty
                continue
            }
            if space { out.append(" ") }
            space = false
            out.append(c)
        }
        return String(out)
    }
}

/// Tokens in memory, for tests and for a session that must not persist.
public final class MemoryTokenVault: AccessTokenVault, @unchecked Sendable {
    // @unchecked: all state is behind `lock`.
    private let lock = NSLock()
    private var items: [String: StoredAccessToken] = [:]

    public init() {}

    public func load() throws -> [StoredAccessToken] { lock.withLock { Array(items.values) } }
    public func save(_ token: StoredAccessToken) throws { lock.withLock { items[token.info.id] = token } }
    public func delete(id: String) throws { _ = lock.withLock { items.removeValue(forKey: id) } }

    /// Everything stored, as raw bytes, for tests that check no token is kept.
    public var storedBytes: Data {
        lock.withLock {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            return (try? encoder.encode(items.values.sorted { $0.info.id < $1.info.id })) ?? Data()
        }
    }
}
