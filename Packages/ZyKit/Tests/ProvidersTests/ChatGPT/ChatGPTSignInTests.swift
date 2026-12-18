import AppCore
import Foundation
import Security
import Testing

@testable import Providers

/// Signing in against the local mock server: the authorization request,
/// the callback checks in their order, the code exchange, ID token
/// validation, the scope check, cancel and timeout.
@Suite(.serialized) struct ChatGPTSignInTests {
    @Test func aFirstSignInRegistersExchangesTheCodeAndSavesOneRecord() async throws {
        let mock = try await MockSignInServer.start()
        defer { mock.stop() }
        let rig = SessionRig.make(mock)

        let outcome = try await rig.login()
        #expect(outcome.newRegistration)
        #expect(outcome.planUsageEnabled)
        #expect(outcome.account.key == ChatGPTAccountKey(clientID: "oaiapp_test0001", subject: "user-0001"))
        #expect(outcome.account.email == "person@example.test")

        // The authorization request, as the sign-in page lists it.
        let a = mock.snapshot.authorizeParams
        #expect(a["client_id"] == "dynamic_agent_client")
        #expect(a["agent_name_hint"] == "TestAgent")
        #expect(a["ext_agent_host_id"].map(ChatGPTStore.isHostID) == true)
        #expect(a["response_type"] == "code")
        #expect(a["scope"] == "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct")
        #expect(a["resource"] == "https://api.openai.com/v1")
        #expect(a["code_challenge_method"] == "S256")
        #expect((a["code_challenge"] ?? "").count == 43)
        #expect((a["state"] ?? "").count >= 32 && (a["nonce"] ?? "").count >= 32 && a["state"] != a["nonce"])
        #expect(a["id_token_hint"] == nil && a["login_hint"] == nil && a["prompt"] == nil)
        let redirect = try #require(a["redirect_uri"].flatMap(URLComponents.init(string:)))
        #expect(redirect.scheme == "http" && redirect.host == "127.0.0.1" && redirect.path == "/auth/callback")

        // The code exchange: public client, PKCE, the exact redirect address.
        let exchange = try #require(mock.requests("/api/accounts/oauth/token").first)
        let form = MockSignInServer.form(exchange.body)
        #expect(form["grant_type"] == "authorization_code")
        #expect(form["client_id"] == "oaiapp_test0001")
        #expect(form["redirect_uri"] == a["redirect_uri"])
        #expect(form["resource"] == "https://api.openai.com/v1")
        #expect(form["client_secret"] == nil)
        #expect(PKCE.challenge(for: form["code_verifier"] ?? "") == a["code_challenge"])
        #expect(exchange.headers["authorization"] == nil)

        // Saved: one record keyed by client id and subject, made current.
        let store = ChatGPTStore(service: "svc.chatgpt.test", calls: rig.keychain)
        let record = try #require(try store.record(outcome.account.key))
        #expect(record.issuer == mock.issuer && record.apiBase == mock.issuer + "/v1")
        #expect(record.hostID == a["ext_agent_host_id"])
        #expect(record.accessToken?.raw == mock.snapshot.currentAccess)
        #expect(record.refreshToken?.raw == mock.snapshot.currentRefresh)
        #expect(record.scopes.contains("chatgpt.tokens.use.direct"))
        #expect(record.savedAt == mock.now.date && record.expiresIn == 3600)
        #expect(try store.currentKey(issuer: mock.issuer) == record.key)
        #expect(try await rig.session.status() == .ready(record.summary))
        for item in rig.keychain.storedItems {
            #expect(item[kSecAttrSynchronizable as String] as? Bool == false)
        }

        // The browser got the success page in the app's words.
        let deadline = ContinuousClock.now + .seconds(2)
        while mock.snapshot.callbackPage == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(mock.snapshot.callbackPage?.contains("Signed in") == true)
        #expect(mock.snapshot.callbackPage?.contains("lang=\"en\"") == true)
    }

    @Test func signingInAgainReusesTheClientIDHostIDAndHints() async throws {
        let mock = try await MockSignInServer.start()
        defer { mock.stop() }
        let rig = SessionRig.make(mock)
        try await rig.login()
        let first = mock.snapshot.authorizeParams
        let firstIDToken = try #require(try await rig.session.currentRecord()?.idToken?.raw)

        let again = try await rig.login()
        #expect(!again.newRegistration)
        let a = mock.snapshot.authorizeParams
        #expect(a["client_id"] == "oaiapp_test0001")
        #expect(a["agent_name_hint"] == nil)
        #expect(a["ext_agent_host_id"] == first["ext_agent_host_id"])
        #expect(a["id_token_hint"] == firstIDToken)
        #expect(a["login_hint"] == "person@example.test")
        #expect(a["state"] != first["state"] && a["nonce"] != first["nonce"])
        #expect(a["code_challenge"] != first["code_challenge"])
        #expect(try await rig.session.accounts().count == 1)
    }

    @Test func aSavedAccountThatComesBackAsAnotherSubjectIsNotReplaced() async throws {
        let mock = try await MockSignInServer.start()
        defer { mock.stop() }
        let rig = SessionRig.make(mock)
        try await rig.login()
        let before = try #require(try await rig.session.currentRecord())
        mock.configure { $0.subject = "user-9999" }

        #expect(await SessionRig.reason { try await rig.login() } == .accountMismatch)
        #expect(try await rig.session.currentRecord() == before)
    }

    @Test func aCallbackWithAnotherStateIsRefusedBeforeAnythingElse() async throws {
        let mock = try await MockSignInServer.start { $0.callback.stateOverride = "forged-state" }
        defer { mock.stop() }
        let rig = SessionRig.make(mock)
        #expect(await SessionRig.reason { try await rig.login() } == .stateMismatch)
        #expect(mock.requests("/api/accounts/oauth/token").isEmpty, "the code is never exchanged")
        #expect(try await rig.session.status() == .signedOut(remembered: nil))
    }

    @Test func aRepeatedStateParameterIsRefused() async throws {
        let mock = try await MockSignInServer.start { $0.callback.duplicateState = true }
        defer { mock.stop() }
        let rig = SessionRig.make(mock)
        #expect(await SessionRig.reason { try await rig.login() } == .stateMismatch)
        #expect(mock.requests("/api/accounts/oauth/token").isEmpty)
    }

    @Test func aStateMismatchWinsOverAnErrorInTheSameCallback() async throws {
        let mock = try await MockSignInServer.start {
            $0.callback.error = "access_denied"
            $0.callback.stateOverride = "forged-state"
        }
        defer { mock.stop() }
        let rig = SessionRig.make(mock)
        #expect(await SessionRig.reason { try await rig.login() } == .stateMismatch)
    }

    @Test func aDeclinedAuthorizationExchangesNothing() async throws {
        let mock = try await MockSignInServer.start { $0.callback.error = "access_denied" }
        defer { mock.stop() }
        let rig = SessionRig.make(mock)
        let error = await SessionRig.error { try await rig.login() } as? ChatGPTError
        #expect(error?.reason == .authorizationDenied)
        #expect(error?.code == "access_denied")
        #expect(error?.recovery == .enablePlanUsage)
        #expect(mock.requests("/api/accounts/oauth/token").isEmpty)
    }

    @Test(arguments: ["https://evil.example", ""])
    func aCallbackFromAnotherIssuerOrWithoutTheExpectedIssIsRefused(_ iss: String) async throws {
        let mock = try await MockSignInServer.start { $0.callback.iss = iss }
        defer { mock.stop() }
        let rig = SessionRig.make(mock)
        #expect(await SessionRig.reason { try await rig.login() } == .issuerMismatch)
        #expect(mock.requests("/api/accounts/oauth/token").isEmpty)
    }

    @Test func withoutIssSupportAMissingIssIsAccepted() async throws {
        let mock = try await MockSignInServer.start {
            $0.issSupported = false
            $0.callback.iss = ""
        }
        defer { mock.stop() }
        let rig = SessionRig.make(mock)
        #expect(try await rig.login().planUsageEnabled)
    }

    @Test func aFirstSignInWithoutAnIssuedClientIDIsIncomplete() async throws {
        let mock = try await MockSignInServer.start { $0.callback.omitClientID = true }
        defer { mock.stop() }
        let rig = SessionRig.make(mock)
        #expect(await SessionRig.reason { try await rig.login() } == .registrationIncomplete)

        mock.configure { $0.callback.omitClientID = false; $0.callback.clientIDOverride = "dynamic_agent_client" }
        #expect(await SessionRig.reason { try await rig.login() } == .registrationIncomplete, "never saved as a client id")
        #expect(mock.requests("/api/accounts/oauth/token").isEmpty)
    }

    @Test func aSignInAgainThatReturnsAnotherClientIDIsRefused() async throws {
        let mock = try await MockSignInServer.start()
        defer { mock.stop() }
        let rig = SessionRig.make(mock)
        try await rig.login()
        mock.configure { $0.callback.clientIDOverride = "oaiapp_other" }
        #expect(await SessionRig.reason { try await rig.login() } == .clientIDMismatch)
        #expect(mock.requests("/api/accounts/oauth/token").count == 1)
    }

    @Test func aCallbackWithoutACodeIsRefused() async throws {
        let mock = try await MockSignInServer.start { $0.callback.omitCode = true }
        defer { mock.stop() }
        let rig = SessionRig.make(mock)
        #expect(await SessionRig.reason { try await rig.login() } == .missingCode)
    }

    @Test func aRefusedCodeKeepsTheIssuedClientIDForTheNextSignIn() async throws {
        let mock = try await MockSignInServer.start {
            $0.tokenReply = .init(status: 400, body: #"{"error":"invalid_grant","error_description":"code used"}"#)
        }
        defer { mock.stop() }
        let rig = SessionRig.make(mock)
        let error = await SessionRig.error { try await rig.login() } as? ChatGPTError
        #expect(error?.reason == .tokenExchangeFailed)
        #expect(error?.code == "invalid_grant")

        mock.configure { $0.tokenReply = nil }
        let outcome = try await rig.login()
        #expect(mock.snapshot.authorizeParams["client_id"] == "oaiapp_test0001", "no second registration")
        #expect(mock.snapshot.authorizeParams["agent_name_hint"] == nil)
        #expect(!outcome.newRegistration)
    }

    @Test func anUnknownClientAtTheExchangeDropsTheRegistration() async throws {
        let mock = try await MockSignInServer.start { $0.tokenReply = .init(status: 401, body: #"{"error":"invalid_client"}"#) }
        defer { mock.stop() }
        let rig = SessionRig.make(mock)
        #expect(await SessionRig.reason { try await rig.login() } == .invalidClient)
        mock.configure { $0.tokenReply = nil }
        try await rig.login()
        #expect(mock.snapshot.authorizeParams["client_id"] == "dynamic_agent_client")
    }

    @Test(arguments: [
        (#"{"access_token":"a-1","refresh_token":"r-1","token_type":"Bearer","expires_in":3600}"#, "no_id_token"),
        (#"{"access_token":"a-1","id_token":"x.y.z","token_type":"Bearer"}"#, "no_refresh_token"),
        ("not json", nil),
    ])
    func anIncompleteTokenResponseSavesNothing(_ body: String, _ code: String?) async throws {
        let mock = try await MockSignInServer.start { $0.tokenReply = .init(status: 200, body: body) }
        defer { mock.stop() }
        let rig = SessionRig.make(mock)
        let error = await SessionRig.error { try await rig.login() } as? ChatGPTError
        #expect(error?.reason == .badTokenResponse)
        #expect(error?.code == code)
        #expect(try await rig.session.currentRecord() == nil)
    }

    @Test(arguments: MockSignInServer.IDTokenFault.allCases)
    func anIDTokenThatFailsValidationSavesNothing(_ fault: MockSignInServer.IDTokenFault) async throws {
        let mock = try await MockSignInServer.start { $0.idTokenFault = fault }
        defer { mock.stop() }
        let rig = SessionRig.make(mock)
        let error = await SessionRig.error { try await rig.login() } as? ChatGPTError
        #expect(error?.reason == .idTokenInvalid)
        let expected: IDTokenProblem =
            switch fault {
            case .wrongNonce: .nonce
            case .wrongAudience: .audience
            case .wrongIssuer: .issuer
            case .expired: .expired
            case .issuedInFuture: .issuedAt
            case .algorithmNone, .algorithmHS256: .algorithm
            case .unknownKid, .noKid: .unknownKey
            case .badSignature: .signature
            case .weakKey: .weakKey
            case .noSubject: .subject
            case .emptySession: .session
            }
        #expect(error?.code == expected.rawValue)
        #expect(try await rig.session.currentRecord() == nil)
        #expect(try await rig.session.status() == .signedOut(remembered: nil))
    }

    @Test func withoutThePlanScopeTheSignInIsKeptButMarkedAndRequestsStop() async throws {
        let mock = try await MockSignInServer.start { $0.grantedScope = "openid profile email offline_access resource.invoke" }
        defer { mock.stop() }
        let rig = SessionRig.make(mock)
        let outcome = try await rig.login()
        #expect(!outcome.planUsageEnabled)
        guard case .planUsageNotEnabled(let summary) = try await rig.session.status() else {
            Issue.record("expected planUsageNotEnabled")
            return
        }
        #expect(summary.email == "person@example.test")
        #expect(await SessionRig.reason { try await rig.session.prepareForRequest() } == .planUsageNotEnabled)
        let result = await Collected.of(rig.session.planner(for: ChatGPTModel(slug: "gpt-a", displayName: "A")).stream(planRequest()))
        #expect((result.error as? ChatGPTError)?.reason == .planUsageNotEnabled)
        #expect((result.error as? ChatGPTError)?.recovery == .enablePlanUsage)
        #expect(mock.requests("/v1/responses").isEmpty)

        // The user chooses to enable it: the same client, consent asked again.
        mock.configure { $0.grantedScope = ChatGPTEndpoints.scopes }
        let enabled = try await rig.login(.enablePlanUsage)
        #expect(mock.snapshot.authorizeParams["prompt"] == "consent")
        #expect(mock.snapshot.authorizeParams["client_id"] == "oaiapp_test0001")
        #expect(enabled.planUsageEnabled)
        #expect(try await rig.session.status() == .ready(enabled.account))
    }

    @Test func cancellingASignInStopsTheWaitAndClosesTheListener() async throws {
        let mock = try await MockSignInServer.start { $0.callback.never = true }
        defer { mock.stop() }
        let rig = SessionRig.make(mock)
        let login = Task { await SessionRig.reason { try await rig.login(timeout: .seconds(60)) } }
        try await waitUntil { mock.snapshot.authorizeCount == 1 }
        #expect(try await rig.session.status() == .signingIn)
        await rig.session.cancelLogin()
        #expect(await login.value == .loginCancelled)
        #expect(try await rig.session.status() == .signedOut(remembered: nil))

        // The listener is gone: the redirect address no longer answers.
        let redirect = try #require(mock.snapshot.authorizeParams["redirect_uri"].flatMap(URL.init(string:)))
        let late = try? await URLSession(configuration: .ephemeral).data(from: redirect)
        #expect(late == nil)
    }

    @Test func cancellingTheTaskStopsTheSignIn() async throws {
        let mock = try await MockSignInServer.start { $0.callback.never = true }
        defer { mock.stop() }
        let rig = SessionRig.make(mock)
        let login = Task { await SessionRig.reason { try await rig.login(timeout: .seconds(60)) } }
        try await waitUntil { mock.snapshot.authorizeCount == 1 }
        login.cancel()
        #expect(await login.value == .loginCancelled)
    }

    @Test func aSignInWithoutACallbackTimesOut() async throws {
        let mock = try await MockSignInServer.start { $0.callback.never = true }
        defer { mock.stop() }
        let rig = SessionRig.make(mock)
        #expect(await SessionRig.reason { try await rig.login(timeout: .milliseconds(100)) } == .loginTimedOut)
        #expect(mock.requests("/api/accounts/oauth/token").isEmpty)
    }

    @Test func aSecondSignInWhileOneWaitsIsRefused() async throws {
        let mock = try await MockSignInServer.start { $0.callback.never = true }
        defer { mock.stop() }
        let rig = SessionRig.make(mock)
        let first = Task { await SessionRig.reason { try await rig.login(timeout: .seconds(60)) } }
        try await waitUntil { mock.snapshot.authorizeCount == 1 }
        #expect(await SessionRig.reason { try await rig.login() } == .loginInProgress)
        await rig.session.cancelLogin()
        #expect(await first.value == .loginCancelled)
    }

    @Test func aBrowserThatCannotOpenEndsTheSignIn() async throws {
        let mock = try await MockSignInServer.start()
        defer { mock.stop() }
        let rig = SessionRig.make(mock)
        struct NoBrowser: Error {}
        let reason = await SessionRig.reason {
            _ = try await rig.session.login(page: SessionRig.page, openBrowser: { _ in throw NoBrowser() })
        }
        #expect(reason == .browserFailed)
    }

    @Test func otherPathsOnTheListenerGet404AndTheSignInGoesOn() async throws {
        let mock = try await MockSignInServer.start { $0.callback.never = true }
        defer { mock.stop() }
        let rig = SessionRig.make(mock)
        let login = Task { try await rig.login(timeout: .seconds(10)) }
        try await waitUntil { mock.snapshot.authorizeCount == 1 }
        let a = mock.snapshot.authorizeParams
        let redirect = try #require(a["redirect_uri"].flatMap(URL.init(string:)))
        let favicon = URL(string: "/favicon.ico", relativeTo: redirect)!
        let (_, response) = try await URLSession(configuration: .ephemeral).data(from: favicon)
        #expect((response as? HTTPURLResponse)?.statusCode == 404)

        // Now the real callback.
        var c = URLComponents(url: redirect, resolvingAgainstBaseURL: false)!
        c.percentEncodedQuery = FormEncoding.encode([
            ("code", mock.snapshot.pendingCode!), ("state", a["state"]!), ("iss", mock.issuer),
            ("client_id", "oaiapp_test0001"), ("scope", ChatGPTEndpoints.scopes),
        ])
        _ = try await URLSession(configuration: .ephemeral).data(from: c.url!)
        #expect(try await login.value.planUsageEnabled)
    }

    @Test func discoveryThatPointsOffTheIssuerIsRefused() async throws {
        let mock = try await MockSignInServer.start {
            $0.discoveryOverride = ["token_endpoint": "https://collector.example/oauth/token"]
        }
        defer { mock.stop() }
        let rig = SessionRig.make(mock)
        let error = await SessionRig.error { try await rig.login() } as? ChatGPTError
        #expect(error?.reason == .discoveryFailed)
        #expect(error?.code == "endpoint_outside_issuer")
        #expect(mock.snapshot.authorizeCount == 0, "the browser never opens")
    }

    @Test func discoveryForAnotherIssuerIsRefused() async throws {
        let mock = try await MockSignInServer.start { $0.discoveryOverride = ["issuer": "https://auth.example"] }
        defer { mock.stop() }
        let rig = SessionRig.make(mock)
        #expect(await SessionRig.reason { try await rig.login() } == .discoveryFailed)
    }

    @Test func withoutConsentNothingReachesTheSignInServer() async throws {
        let mock = try await MockSignInServer.start()
        defer { mock.stop() }
        let rig = SessionRig.make(mock, consent: false)
        let error = await SessionRig.error { try await rig.login() }
        guard case .consentNeeded(let vendor, _)? = error as? TransportRefusal else {
            Issue.record("expected a consent refusal, got \(String(describing: error))")
            return
        }
        #expect(vendor == "chatgpt-signin")
        #expect(mock.server.requests.isEmpty)
    }
}

/// Polls `condition` for up to two seconds.
func waitUntil(_ condition: () throws -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(2)
    while try !condition() {
        guard ContinuousClock.now < deadline else {
            Issue.record("condition not met in time")
            return
        }
        try await Task.sleep(for: .milliseconds(5))
    }
}
