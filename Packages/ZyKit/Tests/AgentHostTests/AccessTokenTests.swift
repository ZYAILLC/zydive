import Foundation
import Security
import Synchronization
import Testing

@testable import AgentHost

@Suite struct AccessTokenTests {
    @Test func anIssuedTokenVerifiesUntilRevoked() async throws {
        let vault = MemoryTokenVault()
        let tokens = AccessTokens(vault: vault)
        let (info, token) = try await tokens.issue(label: "  Claude\nCode  ")
        #expect(info.label == "Claude Code")
        #expect(token.hasPrefix("zyd_"))
        #expect(token.count == 47)
        #expect(await tokens.verify(token) == info)
        #expect(await tokens.isLive(id: info.id))

        try await tokens.revoke(id: info.id)
        #expect(await tokens.verify(token) == nil)
        #expect(await !tokens.isLive(id: info.id))
        #expect(try await tokens.list().isEmpty)
    }

    @Test func onlyTheDigestIsStored() async throws {
        let vault = MemoryTokenVault()
        let tokens = AccessTokens(vault: vault)
        let (_, token) = try await tokens.issue(label: "Tool")
        let stored = String(decoding: vault.storedBytes, as: UTF8.self)
        #expect(!stored.contains(token))
        #expect(!stored.contains(String(token.dropFirst(4))))
        let saved = try #require(try vault.load().first)
        #expect(saved.digest == AccessTokens.digest(token))
        #expect(saved.digest.count == 32)
    }

    @Test func tokensAreUniqueAndOthersAreRefused() async throws {
        let tokens = AccessTokens(vault: MemoryTokenVault())
        let a = try await tokens.issue(label: "A")
        let b = try await tokens.issue(label: "B")
        #expect(a.token != b.token)
        #expect(await tokens.verify(b.token)?.label == "B")
        var flipped = Array(a.token)
        flipped[10] = flipped[10] == "A" ? "B" : "A"
        for wrong in [nil, "", String(flipped), a.token + "x", String(a.token.dropLast()), a.token.uppercased()] as [String?] {
            #expect(await tokens.verify(wrong) == nil, "\(wrong ?? "nil")")
        }
    }

    @Test func revokingOneTokenLeavesTheOthers() async throws {
        let tokens = AccessTokens(vault: MemoryTokenVault())
        let a = try await tokens.issue(label: "A")
        let b = try await tokens.issue(label: "B")
        try await tokens.revoke(id: a.info.id)
        #expect(await tokens.verify(a.token) == nil)
        #expect(await tokens.verify(b.token) == b.info)
    }

    @Test func labelsMustBeShortAndNotEmpty() async {
        let tokens = AccessTokens(vault: MemoryTokenVault())
        await #expect(throws: AccessTokenError.invalidLabel) { try await tokens.issue(label: " \n\t ") }
        await #expect(throws: AccessTokenError.invalidLabel) {
            try await tokens.issue(label: String(repeating: "x", count: 41))
        }
    }

    @Test func aFailingVaultRefusesEverything() async {
        struct Broken: AccessTokenVault {
            struct E: Error {}
            func load() throws -> [StoredAccessToken] { throw E() }
            func save(_ token: StoredAccessToken) throws { throw E() }
            func delete(id: String) throws { throw E() }
        }
        let tokens = AccessTokens(vault: Broken())
        await #expect(throws: AccessTokenError.vault) { try await tokens.issue(label: "A") }
        #expect(await tokens.verify("zyd_" + String(repeating: "a", count: 43)) == nil)
    }

    @Test func constantTimeCompareIsExact() {
        #expect(AccessTokens.constantTimeEqual(Data([1, 2, 3]), Data([1, 2, 3])))
        #expect(!AccessTokens.constantTimeEqual(Data([1, 2, 3]), Data([1, 2, 4])))
        #expect(!AccessTokens.constantTimeEqual(Data([1, 2, 3]), Data([1, 2])))
    }

    // MARK: keychain vault (fake keychain calls; the user's keychain is never touched)

    final class FakeKeychain: TokenKeychainCalls, @unchecked Sendable {
        let added = Locked<[[String: Any]]>([])
        let deleted = Locked<[[String: Any]]>([])
        func add(_ attributes: [String: Any]) -> OSStatus {
            added.withLock { $0.append(attributes) }
            return errSecSuccess
        }
        func copy(_ query: [String: Any]) -> (OSStatus, AnyObject?) {
            let items = added.withLock { $0 }.map { a -> [String: Any] in
                [kSecValueData as String: a[kSecValueData as String]!, kSecAttrAccount as String: a[kSecAttrAccount as String]!]
            }
            return items.isEmpty ? (errSecItemNotFound, nil) : (errSecSuccess, items as AnyObject)
        }
        func delete(_ query: [String: Any]) -> OSStatus {
            deleted.withLock { $0.append(query) }
            return errSecItemNotFound
        }
    }

    @Test func theKeychainVaultStoresTheDigestPerTokenAndNeverSyncs() async throws {
        let fake = FakeKeychain()
        let vault = KeychainTokenVault(service: "test.service", calls: fake)
        let tokens = AccessTokens(vault: vault)
        let (info, token) = try await tokens.issue(label: "Tool")
        let item = try #require(fake.added.withLock { $0.first })
        #expect(item[kSecAttrService as String] as? String == "test.service")
        #expect(item[kSecAttrAccount as String] as? String == info.id)
        #expect(item[kSecAttrSynchronizable as String] as? Bool == false)
        let data = try #require(item[kSecValueData as String] as? Data)
        #expect(!String(decoding: data, as: UTF8.self).contains(token))

        // A fresh book over the same keychain verifies the token.
        let again = AccessTokens(vault: vault)
        #expect(await again.verify(token)?.id == info.id)
        try await again.revoke(id: info.id)  // "not found" counts as gone
        #expect(fake.deleted.withLock { $0.first?[kSecAttrAccount as String] as? String } == info.id)
    }

    @Test func theDefaultServiceIsTheAppsOwn() {
        #expect(KeychainTokenVault.service.hasSuffix(".mcp-token"))
    }
}
