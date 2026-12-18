import AppCore
import Foundation
import Security
import Testing
import TestSupport

@testable import Providers

/// Issuer binding, the keychain layout, token hygiene and the pure pieces
/// (PKCE, ID token rules, date formats, error classification).
@Suite(.serialized) struct ChatGPTBindingTests {
    @Test func aRecordFromAnotherIssuerIsNeverUsed() async throws {
        let a = try await MockSignInServer.start()
        defer { a.stop() }
        let b = try await MockSignInServer.start()
        defer { b.stop() }
        let keychain = FakeKeychain()
        let rigA = SessionRig.make(a, keychain: keychain)
        try await rigA.login()
        let key = try #require(try await rigA.session.currentRecord()?.key)

        // Even pointed at A's record, a session for B does not take it.
        let store = ChatGPTStore(service: "svc.chatgpt.test", calls: keychain)
        try store.setCurrent(key, issuer: b.issuer)
        let rigB = SessionRig.make(b, keychain: keychain)
        #expect(try await rigB.session.status() == .signedOut(remembered: nil))
        #expect(try await rigB.session.accounts().isEmpty)
        await #expect(throws: ProviderError.self) { _ = try await rigB.session.credential(for: "chatgpt") }
        let result = await Collected.of(rigB.session.planner(for: ChatGPTModel(slug: "m", displayName: "M")).stream(planRequest()))
        #expect((result.error as? ChatGPTError)?.reason == .notSignedIn)
        #expect(b.server.requests.isEmpty, "no token went to B")
    }

    @Test func aRecordForAnotherModelAPIIsNeverUsed() async throws {
        let mock = try await MockSignInServer.start()
        defer { mock.stop() }
        let keychain = FakeKeychain()
        try await SessionRig.make(mock, keychain: keychain).login()
        let other = ChatGPTEndpoints(
            issuer: mock.endpoints.issuer, apiBase: try ServiceAddress("http://127.0.0.1:1/v1"))
        let session = ChatGPTSession(
            endpoints: other, store: ChatGPTStore(service: "svc.chatgpt.test", calls: keychain),
            consents: settingsConsents(), wire: URLSessionWire(), now: mock.now.function)
        #expect(try await session.status() == .signedOut(remembered: nil))
    }

    @Test func theSessionGivesNoCredentialToOtherVendors() async throws {
        let mock = try await MockSignInServer.start()
        defer { mock.stop() }
        let rig = SessionRig.make(mock)
        try await rig.login()
        #expect(try await rig.session.credential(for: "openai") == nil)
        #expect(try await rig.session.credential(for: "chatgpt-signin") == nil)
        #expect(try await rig.session.credential(for: "chatgpt") != nil)
    }

    @Test func tokensReachNeitherTheLogNorTheErrors() async throws {
        let mock = try await MockSignInServer.start {
            $0.responseReplies = [
                LocalHTTPServer.Reply(
                    status: 401, headers: ["Content-Type": "application/json"],
                    parts: [.bytes(Data(#"{"error":{"code":"subscription_sharing_invalid_user","message":"Bearer access-9-AbCdEfGhIjKlMnOp rejected"}}"#.utf8))])
            ]
        }
        defer { mock.stop() }
        let rig = SessionRig.make(mock)
        try await rig.login()
        let tokens = [mock.snapshot.currentAccess!, mock.snapshot.currentRefresh!]
        let idToken = try #require(try await rig.session.currentRecord()?.idToken?.raw)
        mock.now.advance(3600)
        try await rig.session.refresh()
        _ = await Collected.of(rig.session.planner(for: ChatGPTModel(slug: "m", displayName: "M")).stream(planRequest()))
        mock.configure { $0.refreshReplies = [.init(status: 400, body: #"{"error":"invalid_grant","error_description":"refresh-1-x"}"#)] }
        mock.now.advance(3600)
        let refreshError = await SessionRig.error { try await rig.session.refresh() }
        _ = try await rig.session.logout()

        let secrets = tokens + [mock.snapshot.currentAccess!, mock.snapshot.currentRefresh!, idToken, "access-9-AbCdEfGhIjKlMnOp"]
        let log = rig.logSink.lines
        #expect(log.contains("chatgpt_login") && log.contains("chatgpt_refresh") && log.contains("chatgpt_logout"))
        for secret in secrets {
            #expect(!log.contains(secret))
            #expect(!"\(String(describing: refreshError))".contains(secret))
        }
        let record = try #require(try await rig.session.currentRecord())
        #expect(!"\(record)".contains("refresh-") && !String(reflecting: record).contains("eyJ"))
    }
}

@Suite struct ChatGPTStoreTests {
    @Test func everyItemIsALocalGenericPasswordUnderTheChatGPTService() throws {
        let fake = FakeKeychain()
        let store = ChatGPTStore(service: "svc.chatgpt.test", calls: fake)
        let host = try store.hostID()
        #expect(try store.hostID() == host, "made once")
        #expect(ChatGPTStore.isHostID(host))
        let record = ChatGPTRecord(
            email: "a@b.test", issuer: "https://auth.example", apiBase: "https://api.example/v1", subject: "s|1",
            clientID: "oaiapp_1", hostID: host, idToken: TokenValue("i"), accessToken: TokenValue("a"),
            refreshToken: TokenValue("r"), tokenType: "Bearer", expiresIn: 3600, scopes: ["openid"],
            savedAt: Date(timeIntervalSince1970: 5), earliestRefreshAt: nil, planUsageEnabled: true, ended: nil)
        try store.save(record)
        try store.setCurrent(record.key, issuer: record.issuer)
        #expect(try store.record(record.key) == record)
        #expect(try store.records(issuer: "https://auth.example") == [record])
        #expect(try store.records(issuer: "https://other.example").isEmpty)
        #expect(try store.currentKey(issuer: record.issuer) == record.key)
        for (call, query) in fake.calls {
            #expect(query[kSecClass as String] as? String == kSecClassGenericPassword as String, "\(call)")
            #expect(query[kSecAttrService as String] as? String == "svc.chatgpt.test")
            #expect(query[kSecAttrSynchronizable as String] as? Bool == false)
            #expect(query[kSecAttrAccessible as String] == nil)
        }
        let accounts = Set(fake.storedItems.compactMap { $0[kSecAttrAccount as String] as? String })
        #expect(accounts == ["host-id", "account:oaiapp_1:s|1", "current:https://auth.example"])
        #expect(ChatGPTStore.service == Brand.keychainServicePrefix + ".chatgpt")
    }

    /// The real login keychain: a throwaway service, removed afterwards.
    /// Touches the user's keychain, so it runs only with live tests on.
    @Test(.enabled(if: LiveTests.ready("ChatGPTStoreTests.roundTripInTheLoginKeychain")))
    func roundTripInTheLoginKeychain() throws {
        let store = ChatGPTStore(service: ChatGPTStore.service + ".test-\(UUID().uuidString)")
        let host = try store.hostID()
        defer {
            try? store.delete(ChatGPTStore.hostItem)
            try? store.setRegistration(nil, issuer: "https://auth.example")
        }
        #expect(try store.hostID() == host)
        try store.setRegistration("oaiapp_live", issuer: "https://auth.example")
        #expect(try store.registration(issuer: "https://auth.example") == "oaiapp_live")
    }

    @Test func aKeychainFailureCarriesItsStatusOnly() throws {
        let fake = FakeKeychain()
        fake.failWith = errSecInteractionNotAllowed
        let store = ChatGPTStore(service: "svc", calls: fake)
        #expect(throws: KeychainError.status(errSecInteractionNotAllowed)) { _ = try store.hostID() }
    }

    @Test func aTokenNeverPrintsItself() throws {
        let token = TokenValue("eyJhbGciOiJSUzI1NiJ9.secret.sig")
        #expect("\(token)" == "<token>")
        #expect(String(reflecting: token) == "<token>")
        var dumped = ""
        dump(token, to: &dumped)
        #expect(!dumped.contains("secret"))
    }

    @Test func onlyTheSessionReadsATokenValue() throws {
        let pattern = try NSRegularExpression(pattern: #"\.raw\b"#)
        let found = try SingleExitTests.uses(pattern, under: "Providers")
        #expect(found.allSatisfy { $0.hasPrefix("ChatGPT/ChatGPTSession.swift:") || $0.hasPrefix("ChatGPT/ChatGPTRecord.swift:") }, "\(found)")
        #expect(found.contains { $0.hasPrefix("ChatGPT/ChatGPTSession.swift:") })
    }
}

@Suite struct ChatGPTPieceTests {
    @Test func theChallengeIsTheUnpaddedBase64urlSHA256OfTheVerifier() {
        // Expected value computed independently (Python hashlib + urlsafe_b64encode, padding removed).
        let pkce = PKCE(verifier: "dBjftJeZ4CVP-mJ92K9Xb0w1NZBSL3aKt5wWaXLxpJ8")
        #expect(pkce.challenge == "gRkt9znZ4d9lDDjs1aASoePBx_ExZZsInggG6_C3RXQ")
        let fresh = PKCE()
        #expect(fresh.verifier.count == 64 && fresh.verifier != PKCE().verifier)
    }

    @Test func anAuthorizationAddressEncodesEveryValue() {
        let url = ChatGPTSession.authorizeURL(
            URL(string: "https://auth.example/api/accounts/authorize")!,
            [("login_hint", "a+b@example.test"), ("scope", "openid profile"), ("redirect_uri", "http://127.0.0.1:9/auth/callback")])
        #expect(url.absoluteString == "https://auth.example/api/accounts/authorize?login_hint=a%2Bb%40example.test&scope=openid%20profile&redirect_uri=http%3A%2F%2F127.0.0.1%3A9%2Fauth%2Fcallback")
    }

    @Test func earliestRefreshAtIsReadInEveryForm() {
        let expected = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(TokenResponse.date(NSNumber(value: 1_800_000_000)) == expected)
        #expect(TokenResponse.date(NSNumber(value: 1_800_000_000_000.0)) == expected)
        #expect(TokenResponse.date("1800000000") == expected)
        #expect(TokenResponse.date("2027-01-15T08:00:00Z") == expected)
        #expect(TokenResponse.date("2027-01-15T08:00:00.000Z") == expected)
        #expect(TokenResponse.date(NSNumber(value: true)) == nil)
        #expect(TokenResponse.date("soon") == nil)
    }

    static func token(aud: Any, azp: String? = nil) -> String {
        var claims: [String: Any] = ["iss": "https://i", "aud": aud, "sub": "s", "exp": 2_000_000_000, "iat": 1_000, "nonce": "n"]
        claims["azp"] = azp
        return TestKeys.jwt(header: ["alg": "RS256", "kid": "k1"], claims: claims, key: TestKeys.strong)
    }

    static let keySet = try! JSONSerialization.data(withJSONObject: ["keys": [TestKeys.jwk(TestKeys.strong, kid: "k1")]])

    @Test func severalAudiencesNeedAnAuthorizedPartyThatIsUs() throws {
        let now = Date(timeIntervalSince1970: 1_500_000_000)
        func verify(_ t: String) -> IDTokenProblem? {
            do {
                _ = try IDTokenVerifier.verify(t, keySet: Self.keySet, issuer: "https://i", clientID: "c", nonce: "n", now: now)
                return nil
            } catch { return error }
        }
        #expect(verify(Self.token(aud: "c")) == nil)
        #expect(verify(Self.token(aud: ["c", "x"])) == .audience)
        #expect(verify(Self.token(aud: ["c", "x"], azp: "x")) == .audience)
        #expect(verify(Self.token(aud: ["c", "x"], azp: "c")) == nil)
        #expect(verify(Self.token(aud: 7)) == .audience)
        #expect(verify("a.b") == .malformed)
        // Two keys with one kid: ambiguous, refused.
        let doubled = try JSONSerialization.data(withJSONObject: ["keys": [TestKeys.jwk(TestKeys.strong, kid: "k1"), TestKeys.jwk(TestKeys.other, kid: "k1")]])
        #expect(throws: IDTokenProblem.unknownKey) {
            _ = try IDTokenVerifier.verify(Self.token(aud: "c"), keySet: doubled, issuer: "https://i", clientID: "c", nonce: "n", now: now)
        }
    }

    @Test func theCallbackPageEscapesTheAppsText() {
        let page = CallbackPage(
            successTitle: "<b>OK</b>", successBody: "a & b", failureTitle: "x", failureBody: "y", language: "zh-Hans")
        let html = page.html(success: true)
        #expect(html.contains("&lt;b&gt;OK&lt;/b&gt;") && html.contains("a &amp; b") && html.contains("lang=\"zh-Hans\""))
        #expect(!html.contains("<b>"))
    }

    @Test(arguments: [
        ("subscription_sharing_usage_limit_exceeded", 429, ChatGPTError.Reason.usageLimitReached),
        ("subscription_sharing_usage_unavailable", 503, .usageUnavailable),
        ("subscription_sharing_user_unavailable", 503, .userUnavailable),
        ("subscription_sharing_user_not_eligible", 403, .userNotEligible),
        ("subscription_sharing_unsupported_capability", 400, .unsupportedCapability),
        ("subscription_sharing_invalid_user", 401, .invalidUser),
        ("subscription_sharing_route_not_supported", 403, .routeNotSupported),
        ("chatpass_v2_scope_not_authorized", 403, .permissionNotAuthorized),
        ("chatpass_v2_invalid_authorization_context", 403, .permissionNotAuthorized),
        ("chatgpt_sign_in_required", 0, .signInRequired),
    ])
    func structuredCodesAreClassified(_ code: String, _ status: Int, _ reason: ChatGPTError.Reason) {
        let error = ProviderError(.badReply, status: status == 0 ? nil : status, code: code, requestID: "req_1")
        #expect(ChatGPTError.classify(error)?.reason == reason)
    }

    @Test func admissionErrorsAreClassifiedByStatusAndOtherErrorsStay() {
        #expect(ChatGPTError.classify(ProviderError(.unauthorized, status: 401))?.reason == .admissionUnauthorized)
        #expect(ChatGPTError.classify(ProviderError(.forbidden(region: true), status: 403))?.reason == .admissionForbidden)
        #expect(ChatGPTError.classify(ProviderError(.overloaded, status: 503))?.reason == .admissionUnavailable)
        #expect(ChatGPTError.classify(ProviderError(.overloaded, status: 500)) == nil)
        #expect(ChatGPTError.classify(ProviderError(.truncated)) == nil)
        #expect(ChatGPTError.classify(ProviderError(.rateLimited(retryAfter: nil), status: 429, code: "rate_limit_exceeded")) == nil)
    }

    @Test func theProductionEndpointsAndVendorsAreTheDocumentedOnes() {
        let e = ChatGPTEndpoints.production
        #expect(e.issuerString == "https://auth.openai.com")
        #expect(e.apiBase.normalized == "https://api.openai.com/v1")
        #expect(e.signInVendor.auth == VendorAuth(scheme: .none, required: false))
        #expect(e.apiVendor.auth == VendorAuth(scheme: .bearer, required: true))
        #expect(e.apiVendor.baseURL == e.apiBase && e.signInVendor.baseURL == e.issuer)
        #expect(e.apiVendor.wireProtocol == .responses)
        let scopes = e.consentScopes()
        #expect(scopes.map(\.vendor) == ["chatgpt-signin", "chatgpt"])
        #expect(scopes[0].categories.isEmpty && scopes[1].categories == ConsentCategory.task)
        #expect(ChatGPTEndpoints.manageUsageURL.absoluteString == "https://chatgpt.com/settings/usage")
    }

    @Test func everyReasonHasAMessageKeyAndARecovery() {
        let keys = Set(ChatGPTError.Reason.allCases.map { ChatGPTError($0).messageKey })
        #expect(keys.count == ChatGPTError.Reason.allCases.count)
        #expect(keys.allSatisfy { $0.hasPrefix("errors.chatgpt.") && !$0.contains("_") })
        #expect(ChatGPTError(.usageLimitReached).plannerFailure == .quota)
        #expect(ChatGPTError(.usageLimitReached).recovery == .manageUsage)
    }
}
