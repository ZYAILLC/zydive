import AppCore
import Foundation
import Security
import Synchronization
import TestSupport
import Testing

@testable import Providers

/// An in-memory keychain that records every query, so the tests can check
/// exactly what the store asks the Security framework for.
final class FakeKeychain: KeychainCalls, @unchecked Sendable {
    // @unchecked: all state is behind `lock`; the dictionaries hold only
    // plist values copied in.
    private let lock = NSLock()
    private var items: [String: [String: Any]] = [:]
    private var log: [(call: String, query: [String: Any])] = []
    var failWith: OSStatus?

    var calls: [(call: String, query: [String: Any])] { lock.withLock { log } }
    var storedItems: [[String: Any]] { lock.withLock { Array(items.values) } }

    private func key(_ q: [String: Any]) -> String {
        "\(q[kSecAttrService as String] as? String ?? "")|\(q[kSecAttrAccount as String] as? String ?? "")"
    }

    func add(_ attributes: [String: Any]) -> OSStatus {
        lock.withLock {
            log.append(("add", attributes))
            if let failWith { return failWith }
            let k = key(attributes)
            if items[k] != nil { return errSecDuplicateItem }
            items[k] = attributes
            return errSecSuccess
        }
    }

    func update(_ query: [String: Any], _ changes: [String: Any]) -> OSStatus {
        lock.withLock {
            log.append(("update", query))
            if let failWith { return failWith }
            let k = key(query)
            guard items[k] != nil else { return errSecItemNotFound }
            items[k]!.merge(changes) { _, new in new }
            return errSecSuccess
        }
    }

    func copy(_ query: [String: Any]) -> (OSStatus, AnyObject?) {
        lock.withLock {
            log.append(("copy", query))
            if let failWith { return (failWith, nil) }
            let service = query[kSecAttrService as String] as? String
            let account = query[kSecAttrAccount as String] as? String
            let found = items.values.filter {
                $0[kSecAttrService as String] as? String == service
                    && (account == nil || $0[kSecAttrAccount as String] as? String == account)
            }
            guard !found.isEmpty else { return (errSecItemNotFound, nil) }
            let wantsData = query[kSecReturnData as String] as? Bool == true
            let attributes = found.map { $0.filter { $0.key != kSecValueData as String } }
            if (query[kSecMatchLimit as String] as? String) == (kSecMatchLimitAll as String) {
                return (errSecSuccess, attributes as NSArray)
            }
            if wantsData { return (errSecSuccess, found[0][kSecValueData as String] as AnyObject?) }
            return (errSecSuccess, attributes[0] as NSDictionary)
        }
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        lock.withLock {
            log.append(("delete", query))
            if let failWith { return failWith }
            return items.removeValue(forKey: key(query)) == nil ? errSecItemNotFound : errSecSuccess
        }
    }
}

@Suite struct KeychainStoreTests {
    static let key = "sk-test-Ab3dEf6hIj9kLm2nOp5qRs8tUv1wXy4Q7zX"

    @Test func everyItemIsALocalGenericPasswordInTheLoginKeychain() throws {
        let fake = FakeKeychain()
        let store = KeychainStore(service: "svc.test", calls: fake)
        try store.save(try Secret(Self.key), for: "openai")
        _ = try store.hint(for: "openai")
        _ = try store.secret(for: "openai")
        try store.remove(vendor: "openai")
        #expect(fake.calls.count >= 5)
        for (call, query) in fake.calls {
            #expect(query[kSecClass as String] as? String == kSecClassGenericPassword as String, "\(call)")
            #expect(query[kSecAttrService as String] as? String == "svc.test")
            #expect(query[kSecAttrAccount as String] as? String == "openai")
            #expect(query[kSecAttrSynchronizable as String] as? Bool == false, "never synced off this Mac")
            #expect(query[kSecAttrAccessible as String] == nil, "kSecAttrAccessible is left unset")
            #expect(query[kSecUseDataProtectionKeychain as String] == nil, "the login keychain, not data protection")
        }
    }

    @Test func theStandardServiceIsTheBrandPrefix() {
        #expect(KeychainStore.apiKeyService == Brand.keychainServicePrefix + ".api-key")
        #expect(KeychainStore().service == KeychainStore.apiKeyService)
    }

    @Test func savingTwiceReplacesTheKey() throws {
        let fake = FakeKeychain()
        let store = KeychainStore(service: "svc.test", calls: fake)
        try store.save(try Secret(Self.key), for: "openai")
        try store.save(try Secret("sk-test-second-key-000000WXYZ"), for: "openai")
        #expect(fake.storedItems.count == 1)
        #expect(try store.secret(for: "openai")?.unprotectedValue == "sk-test-second-key-000000WXYZ")
        #expect(try store.hint(for: "openai")?.lastFour == "WXYZ")
        #expect(fake.calls.map(\.call).prefix(3) == ["update", "add", "update"])
    }

    @Test func showingTheKeyShowsTheLastFourAndNeverReadsTheKey() throws {
        let fake = FakeKeychain()
        let store = KeychainStore(service: "svc.test", calls: fake)
        try store.save(try Secret(Self.key), for: "openai")
        try store.save(try Secret("short-key"), for: "lmstudio")
        let before = fake.calls.count
        #expect(try store.hint(for: "openai")?.masked == "••••Q7zX")
        #expect(try store.hint(for: "lmstudio")?.masked == "••••", "a short key shows none of itself")
        #expect(try store.hint(for: "gemini") == nil)
        #expect(try store.savedKeys() == ["openai": KeyHint(lastFour: "Q7zX"), "lmstudio": KeyHint(lastFour: nil)])
        for (_, query) in fake.calls.dropFirst(before) {
            #expect(query[kSecReturnData as String] == nil, "hints read attributes only")
        }
    }

    @Test func removingAKeyThatIsNotThereIsFine() throws {
        let store = KeychainStore(service: "svc.test", calls: FakeKeychain())
        try store.remove(vendor: "openai")
        #expect(try store.secret(for: "openai") == nil)
    }

    @Test func failuresCarryTheStatusOnly() throws {
        let fake = FakeKeychain()
        fake.failWith = errSecAuthFailed
        let store = KeychainStore(service: "svc.test", calls: fake)
        let error = #expect(throws: KeychainError.self) { try store.save(try Secret(Self.key), for: "openai") }
        #expect(error == .status(errSecAuthFailed))
        #expect(!"\(String(describing: error))".contains("Q7zX"))
    }

    @Test(arguments: ["", "OpenAI", "a/b", "a b", "vendor\u{0}", String(repeating: "a", count: 65)])
    func vendorIDsThatCannotNameAnItemAreRefused(vendor: String) throws {
        let fake = FakeKeychain()
        let store = KeychainStore(service: "svc.test", calls: fake)
        #expect(throws: KeychainError.invalidVendor) { try store.save(try Secret(Self.key), for: vendor) }
        #expect(fake.calls.isEmpty)
    }

    @Test func theTransportReadsTheSavedKey() async throws {
        let store = KeychainStore(service: "svc.test", calls: FakeKeychain())
        try store.save(try Secret(Self.key), for: "openai")
        #expect(try await store.credential(for: "openai")?.unprotectedValue == Self.key)
        #expect(try await store.credential(for: "gemini") == nil)
    }

    /// The real login keychain: save, show, read and delete a throwaway
    /// item. Touches the user's keychain, so it runs only with live tests on.
    @Test(.enabled(if: LiveTests.ready("KeychainStoreTests.roundTripInTheLoginKeychain")))
    func roundTripInTheLoginKeychain() throws {
        let store = KeychainStore(service: KeychainStore.apiKeyService + ".test-\(UUID().uuidString)")
        defer { try? store.remove(vendor: "openai") }
        try store.save(try Secret(Self.key), for: "openai")
        #expect(try store.hint(for: "openai")?.lastFour == "Q7zX")
        #expect(try store.secret(for: "openai")?.unprotectedValue == Self.key)
        try store.remove(vendor: "openai")
        #expect(try store.secret(for: "openai") == nil)
    }
}

@Suite struct SecretTests {
    @Test func typedKeysAreTrimmedAndChecked() throws {
        #expect(try Secret("  sk-abc\n").unprotectedValue == "sk-abc")
        #expect(throws: Secret.Problem.empty) { try Secret(" \n ") }
        #expect(throws: Secret.Problem.whiteSpaceInside) { try Secret("sk-abc def") }
        #expect(throws: Secret.Problem.whiteSpaceInside) { try Secret("sk-abc\ndef") }
        #expect(throws: Secret.Problem.notPlainText) { try Secret("sk-密钥") }
        #expect(throws: Secret.Problem.notPlainText) { try Secret("sk-\u{7F}x") }
        #expect(throws: Secret.Problem.tooLong) { try Secret(String(repeating: "a", count: Secret.maxLength + 1)) }
    }

    @Test func aSecretNeverPrintsItself() throws {
        let value = "sk-test-NeverPrint-0123456789-Q7zX"
        let secret = try Secret(value)
        var dumped = ""
        dump(secret, to: &dumped)
        let renderings = [
            "\(secret)", String(describing: secret), String(reflecting: secret), dumped,
            "\(Mirror(reflecting: secret).children.map { "\($0.label ?? ""):\($0.value)" })",
            "\([secret])", "\(Optional(secret) as Any)",
        ]
        for text in renderings {
            #expect(!text.contains("NeverPrint"), "\(text)")
            #expect(!text.contains("Q7zX"), "\(text)")
        }
    }

    @Test func theHintIsTheLastFourOfALongKey() throws {
        #expect(try Secret("sk-0123456789abcd").hint.lastFour == "abcd")
        #expect(try Secret("sk-1234567").hint.lastFour == nil)
        #expect(KeyHint(lastFour: "toolong").lastFour == nil)
    }
}
