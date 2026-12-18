import AppCore
import Foundation
import Security

/// Sign in with ChatGPT state in the login keychain, all under one service
/// (`<Brand.keychainServicePrefix>.chatgpt`), never synchronizable:
///
/// - `host-id`: this Mac's `ext_agent_host_id` (`urn:uuid:...`), made once
///   and kept for good (signing out keeps it).
/// - `account:<client_id>:<sub>`: one record per signed-in account, written
///   whole (`ChatGPTRecord`).
/// - `current:<issuer>`: which account is in use for that sign-in server.
/// - `registration:<issuer>`: the client id issued by the last registration,
///   kept as soon as the callback returns it, so a failed token exchange
///   signs in again with it instead of registering anew.
///
/// Like the API-key store, `kSecAttrAccessible` is not set (login keychain).
/// Nothing here logs; errors carry status codes only.
public struct ChatGPTStore: Sendable {
    public static let service = Brand.keychainServicePrefix + ".chatgpt"

    public let service: String
    let calls: any KeychainCalls

    public init(service: String = ChatGPTStore.service) {
        self.init(service: service, calls: SystemKeychainCalls())
    }

    init(service: String, calls: any KeychainCalls) {
        self.service = service
        self.calls = calls
    }

    static let hostItem = "host-id"

    /// This Mac's host id, made on first use.
    public func hostID() throws(KeychainError) -> String {
        if let data = try read(Self.hostItem), let text = String(data: data, encoding: .utf8),
            Self.isHostID(text)
        {
            return text
        }
        let id = "urn:uuid:" + UUID().uuidString.lowercased()
        try write(Self.hostItem, Data(id.utf8), label: "host")
        return id
    }

    /// `urn:uuid:` and a hyphenated lowercase UUID.
    static func isHostID(_ text: String) -> Bool {
        guard text.hasPrefix("urn:uuid:") else { return false }
        let rest = String(text.dropFirst("urn:uuid:".count))
        return UUID(uuidString: rest) != nil && rest == rest.lowercased()
    }

    // MARK: records

    public func record(_ key: ChatGPTAccountKey) throws(KeychainError) -> ChatGPTRecord? {
        guard let data = try read(key.itemName) else { return nil }
        guard let record = try? Self.decoder.decode(ChatGPTRecord.self, from: data), record.key == key else {
            throw .unreadableItem
        }
        return record
    }

    public func save(_ record: ChatGPTRecord) throws(KeychainError) {
        let data: Data
        do {
            data = try Self.encoder.encode(record)
        } catch {
            throw .unreadableItem
        }
        try write(record.key.itemName, data, label: "account")
    }

    /// Every saved record for `issuer`.
    public func records(issuer: String) throws(KeychainError) -> [ChatGPTRecord] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: false,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        let (status, result) = calls.copy(query)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw .status(status) }
        guard let items = result as? [[String: Any]] else { throw .unreadableItem }
        var out: [ChatGPTRecord] = []
        for item in items {
            guard let name = item[kSecAttrAccount as String] as? String, name.hasPrefix("account:"),
                let data = try read(name), let record = try? Self.decoder.decode(ChatGPTRecord.self, from: data),
                record.issuer == issuer
            else { continue }
            out.append(record)
        }
        return out.sorted { $0.savedAt > $1.savedAt }
    }

    public func remove(_ key: ChatGPTAccountKey) throws(KeychainError) {
        try delete(key.itemName)
    }

    // MARK: pointers

    public func currentKey(issuer: String) throws(KeychainError) -> ChatGPTAccountKey? {
        guard let data = try read("current:" + issuer) else { return nil }
        return try? Self.decoder.decode(ChatGPTAccountKey.self, from: data)
    }

    public func setCurrent(_ key: ChatGPTAccountKey?, issuer: String) throws(KeychainError) {
        guard let key else { return try delete("current:" + issuer) }
        guard let data = try? Self.encoder.encode(key) else { throw .unreadableItem }
        try write("current:" + issuer, data, label: "current")
    }

    public func registration(issuer: String) throws(KeychainError) -> String? {
        try read("registration:" + issuer).flatMap { String(data: $0, encoding: .utf8) }
    }

    public func setRegistration(_ clientID: String?, issuer: String) throws(KeychainError) {
        guard let clientID else { return try delete("registration:" + issuer) }
        try write("registration:" + issuer, Data(clientID.utf8), label: "registration")
    }

    // MARK: items

    private func query(_ name: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: name,
            kSecAttrSynchronizable as String: false,
        ]
    }

    func read(_ name: String) throws(KeychainError) -> Data? {
        var q = query(name)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        let (status, result) = calls.copy(q)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw .status(status) }
        guard let data = result as? Data else { throw .unreadableItem }
        return data
    }

    /// Replaces the whole item in one call (update, or add when missing).
    func write(_ name: String, _ data: Data, label: String) throws(KeychainError) {
        let q = query(name)
        let changes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrLabel as String: "\(Brand.appName) ChatGPT sign-in (\(label))",
        ]
        let status = calls.update(q, changes)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw .status(status) }
        let added = calls.add(q.merging(changes) { _, new in new })
        guard added == errSecSuccess else { throw .status(added) }
    }

    func delete(_ name: String) throws(KeychainError) {
        let status = calls.delete(query(name))
        guard status == errSecSuccess || status == errSecItemNotFound else { throw .status(status) }
    }

    static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        e.outputFormatting = [.sortedKeys]
        return e
    }

    static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }
}
