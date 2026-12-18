import AppCore
import Foundation
import Testing

@testable import Providers

/// Refreshing and signing out against the local mock server, on a clock
/// moved by hand.
@Suite(.serialized) struct ChatGPTRefreshTests {
    static func signedIn(_ configure: (inout MockSignInServer.State) -> Void = { _ in }) async throws
        -> (MockSignInServer, SessionRig)
    {
        let mock = try await MockSignInServer.start(configure: configure)
        let rig = SessionRig.make(mock)
        try await rig.login()
        return (mock, rig)
    }

    @Test func aFreshTokenIsNotRefreshed() async throws {
        let (mock, rig) = try await Self.signedIn()
        defer { mock.stop() }
        mock.now.advance(3600 - 301)
        #expect(try await rig.session.refresh() == .notNeeded)
        try await rig.session.prepareForRequest()
        #expect(await rig.session.refreshRequestsSent == 0)
    }

    @Test func nearExpiryTheWholeTokenSetIsReplacedWithoutAskingForScopes() async throws {
        let (mock, rig) = try await Self.signedIn()
        defer { mock.stop() }
        let before = try #require(try await rig.session.currentRecord())
        mock.now.advance(3600 - 299)

        #expect(try await rig.session.refresh() == .refreshed)
        let request = try #require(mock.requests("/api/accounts/oauth/token").last)
        let form = MockSignInServer.form(request.body)
        #expect(form["grant_type"] == "refresh_token")
        #expect(form["client_id"] == "oaiapp_test0001")
        #expect(form["refresh_token"] == before.refreshToken?.raw)
        #expect(form["resource"] == "https://api.openai.com/v1")
        #expect(form["scope"] == nil)

        let after = try #require(try await rig.session.currentRecord())
        #expect(after.accessToken?.raw == mock.snapshot.currentAccess && after.accessToken != before.accessToken)
        #expect(after.refreshToken?.raw == mock.snapshot.currentRefresh && after.refreshToken != before.refreshToken)
        #expect(after.savedAt == mock.now.date)
        #expect(after.idToken == before.idToken, "a refresh without an ID token keeps the old one for hints")
        #expect(after.key == before.key)
    }

    @Test func concurrentRefreshesSendOneRequest() async throws {
        let (mock, rig) = try await Self.signedIn { $0.refreshDelay = 0.2 }
        defer { mock.stop() }
        mock.now.advance(3600)
        let session = rig.session
        let outcomes = try await withThrowingTaskGroup(of: ChatGPTRefreshOutcome.self) { group in
            for _ in 0..<8 { group.addTask { try await session.refresh() } }
            for _ in 0..<4 { group.addTask { try await session.prepareForRequest(); return .refreshed } }
            return try await group.reduce(into: [ChatGPTRefreshOutcome]()) { $0.append($1) }
        }
        #expect(outcomes.count == 12)
        #expect(await session.refreshRequestsSent == 1)
        #expect(mock.requests("/api/accounts/oauth/token").count == 2, "the sign-in exchange and one refresh")
    }

    @Test func concurrentForcedRefreshesSendOneRequest() async throws {
        let (mock, rig) = try await Self.signedIn { $0.refreshDelay = 0.2 }
        defer { mock.stop() }
        let session = rig.session
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<5 { group.addTask { try await session.refresh(force: true) } }
            try await group.waitForAll()
        }
        #expect(await session.refreshRequestsSent == 1)
    }

    @Test func aForcedRefreshIsHonouredEvenWhileTheTokenIsFresh() async throws {
        let (mock, rig) = try await Self.signedIn()
        defer { mock.stop() }
        #expect(try await rig.session.refresh() == .notNeeded)
        #expect(try await rig.session.refresh(force: true) == .refreshed)
        #expect(await rig.session.refreshRequestsSent == 1)
    }

    @Test func aForcedCallerDoesNotSettleForARefreshThatFoundNothingToDo() async throws {
        let (mock, rig) = try await Self.signedIn { $0.refreshDelay = 0.1 }
        defer { mock.stop() }
        let session = rig.session
        async let plain = session.refresh()
        async let forced = session.refresh(force: true)
        let results = try await [plain, forced]
        #expect(results.contains(.refreshed))
        #expect(await session.refreshRequestsSent == 1)
    }

    @Test(arguments: [MockSignInServer.Earliest.seconds(1_800_003_500), .text("2027-01-15T08:58:20Z")])
    func earliestRefreshAtIsSavedAndHonoured(_ earliest: MockSignInServer.Earliest) async throws {
        // 1_800_003_500 is 3500 s after the test clock's start; the text form is the same instant.
        let (mock, rig) = try await Self.signedIn { $0.earliestRefreshAt = earliest }
        defer { mock.stop() }
        let saved = try #require(try await rig.session.currentRecord()?.earliestRefreshAt)
        #expect(saved == Date(timeIntervalSince1970: 1_800_003_500))

        // Inside the refresh window but before the earliest time, with a working token: wait.
        mock.now.advance(3400)
        #expect(try await rig.session.refresh() == .notNeeded)
        #expect(await SessionRig.reason { try await rig.session.refresh(force: true) } == .refreshTooEarly)
        #expect(await rig.session.refreshRequestsSent == 0)

        // Past the earliest time: refreshed.
        mock.now.advance(101)
        #expect(try await rig.session.refresh() == .refreshed)
    }

    @Test func anExpiredTokenIsRefreshedEvenBeforeTheEarliestTime() async throws {
        let (mock, rig) = try await Self.signedIn { $0.earliestRefreshAt = .seconds(1_800_010_000) }
        defer { mock.stop() }
        mock.now.advance(3600)
        #expect(try await rig.session.refresh() == .refreshed)
    }

    @Test(arguments: [
        "invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
        "refresh_token_invalidated", "refresh_token_reused",
    ])
    func aTerminalRefreshErrorClearsTheTokensAndKeepsTheRegistration(_ code: String) async throws {
        let (mock, rig) = try await Self.signedIn()
        defer { mock.stop() }
        let before = try #require(try await rig.session.currentRecord())
        mock.configure { $0.refreshReplies = [.init(status: 400, body: "{\"error\":\"\(code)\"}")] }
        mock.now.advance(3600)

        let error = await SessionRig.error { try await rig.session.refresh() } as? ChatGPTError
        #expect(error?.reason == .signInRequired)
        #expect(error?.code == code)
        #expect(error?.recovery == .signIn)
        let after = try #require(try await rig.session.currentRecord())
        #expect(after.accessToken == nil && after.refreshToken == nil)
        #expect(after.clientID == before.clientID && after.hostID == before.hostID && after.subject == before.subject)
        #expect(try await rig.session.status() == .signInRequired(after.summary))

        // Nothing more is sent with the dead tokens.
        let sent = mock.server.requests.count
        #expect(await SessionRig.reason { try await rig.session.prepareForRequest() } == .signInRequired)
        #expect(mock.server.requests.count == sent)

        // Signing in again uses the kept client id.
        try await rig.login()
        #expect(mock.snapshot.authorizeParams["client_id"] == "oaiapp_test0001")
        #expect(mock.snapshot.authorizeParams["id_token_hint"] == before.idToken?.raw)
    }

    @Test func anUnknownClientAtRefreshDropsTheRegistration() async throws {
        let (mock, rig) = try await Self.signedIn()
        defer { mock.stop() }
        mock.configure { $0.refreshReplies = [.init(status: 401, body: #"{"error":"invalid_client"}"#)] }
        mock.now.advance(3600)
        #expect(await SessionRig.reason { try await rig.session.refresh() } == .invalidClient)
        #expect(try await rig.session.status() == .signedOut(remembered: nil))
        try await rig.login()
        #expect(mock.snapshot.authorizeParams["client_id"] == "dynamic_agent_client")
    }

    @Test(arguments: [503, 500])
    func aPassingRefreshFailureKeepsTheTokensAndTheWorkingTokenIsStillUsed(_ status: Int) async throws {
        let (mock, rig) = try await Self.signedIn()
        defer { mock.stop() }
        let before = try #require(try await rig.session.currentRecord())
        mock.configure { $0.refreshReplies = [.init(status: status, body: "{}"), .init(status: status, body: "{}")] }
        mock.now.advance(3600 - 100)

        #expect(await SessionRig.reason { try await rig.session.refresh() } == .refreshFailed)
        #expect(try await rig.session.currentRecord() == before)
        // Still 100 s left: a request may go out with the current token.
        try await rig.session.prepareForRequest()
        // Expired: it may not.
        mock.now.advance(200)
        mock.configure { $0.refreshReplies = [.init(status: status, body: "{}")] }
        #expect(await SessionRig.reason { try await rig.session.prepareForRequest() } == .refreshFailed)
        #expect(try await rig.session.currentRecord()?.refreshToken == before.refreshToken)
    }

    @Test func twoProcessesRefreshingTogetherSendOneRequest() async throws {
        let mock = try await MockSignInServer.start { $0.refreshDelay = 0.2 }
        defer { mock.stop() }
        let scratch = ScratchFolder()
        defer { scratch.cleanUp() }
        let lock = scratch.url.appending(path: "refresh.lock")
        let keychain = FakeKeychain()
        let one = SessionRig.make(mock, keychain: keychain, lockFile: lock)
        let two = SessionRig.make(mock, keychain: keychain, lockFile: lock)
        try await one.login()
        mock.now.advance(3600)

        async let a = one.session.refresh()
        async let b = two.session.refresh()
        let outcomes = try await [a, b]
        #expect(outcomes.sorted { "\($0)" < "\($1)" } == [.byOtherProcess, .refreshed])
        #expect(mock.requests("/api/accounts/oauth/token").count == 2, "the sign-in exchange and one refresh")
    }

    /// The settings page, onboarding, tasks and the bench tool each build a
    /// session; built through `shared`, they all lock the same file, so a
    /// settings refresh racing a task refresh sends the rotating token once.
    @Test func sessionsBuiltForTheAppShareOneLockAndRefreshOnce() async throws {
        let scratch = ScratchFolder()
        defer { scratch.cleanUp() }
        let folder = DataDirectory(url: scratch.url.appending(path: "data", directoryHint: .isDirectory))
        let settingsSession = ChatGPTSession.shared(
            consents: settingsConsents(), wire: URLSessionWire(), directory: folder)
        let taskSession = ChatGPTSession.shared(consents: settingsConsents(), wire: URLSessionWire(), directory: folder)
        let lock = try #require(ChatGPTSession.sharedRefreshLockFile(in: folder))
        #expect(settingsSession.refreshLock?.url == lock)
        #expect(taskSession.refreshLock?.url == lock)
        #expect(lock.lastPathComponent == ChatGPTSession.refreshLockName)

        let mock = try await MockSignInServer.start { $0.refreshDelay = 0.2 }
        defer { mock.stop() }
        let keychain = FakeKeychain()
        let one = SessionRig.make(mock, keychain: keychain, lockFile: lock)
        let two = SessionRig.make(mock, keychain: keychain, lockFile: lock)
        try await one.login()
        mock.now.advance(3600)
        async let a = one.session.refresh()
        async let b = two.session.refresh()
        let outcomes = try await [a, b]
        #expect(outcomes.sorted { "\($0)" < "\($1)" } == [.byOtherProcess, .refreshed])
        #expect(mock.requests("/api/accounts/oauth/token").count == 2, "the sign-in exchange and one refresh")
        #expect(try await two.session.currentRecord()?.hasTokens == true, "nobody was signed out")
    }

    // MARK: sign-out

    @Test func signingOutRevokesTheRefreshTokenAndKeepsTheRegistration() async throws {
        let (mock, rig) = try await Self.signedIn()
        defer { mock.stop() }
        let before = try #require(try await rig.session.currentRecord())

        let outcome = try await rig.session.logout()
        #expect(outcome == ChatGPTLogoutOutcome(hadSession: true, revocationConfirmed: true))
        let revoke = try #require(mock.requests("/api/accounts/oauth/revoke").first)
        let form = MockSignInServer.form(revoke.body)
        #expect(form["token"] == before.refreshToken?.raw)
        #expect(form["token_type_hint"] == "refresh_token")
        #expect(form["client_id"] == "oaiapp_test0001")

        let after = try #require(try await rig.session.currentRecord())
        #expect(after.accessToken == nil && after.refreshToken == nil && after.idToken == nil)
        #expect(after.clientID == before.clientID && after.hostID == before.hostID)
        #expect(try await rig.session.status() == .signedOut(remembered: after.summary))

        // Requests stop.
        let result = await Collected.of(rig.session.planner(for: ChatGPTModel(slug: "gpt-a", displayName: "A")).stream(planRequest()))
        #expect((result.error as? ChatGPTError)?.reason == .notSignedIn)
        #expect(mock.requests("/v1/responses").isEmpty)

        // Signing in again: same client and host, no ID token hint after signing out.
        try await rig.login()
        let a = mock.snapshot.authorizeParams
        #expect(a["client_id"] == "oaiapp_test0001" && a["ext_agent_host_id"] == before.hostID)
        #expect(a["id_token_hint"] == nil)
    }

    @Test func aRevocationServerErrorIsRetriedWithBackoff() async throws {
        let (mock, rig) = try await Self.signedIn()
        defer { mock.stop() }
        mock.configure { $0.revokeReplies = [.init(status: 503, body: ""), .init(status: 502, body: "")] }
        let outcome = try await rig.session.logout()
        #expect(outcome.revocationConfirmed)
        #expect(mock.requests("/api/accounts/oauth/revoke").count == 3)
        #expect(rig.sleeper.recorded == [0.5, 2])
    }

    @Test func anUnconfirmedRevocationStillClearsTheTokens() async throws {
        let (mock, rig) = try await Self.signedIn()
        defer { mock.stop() }
        mock.configure { $0.revokeReplies = Array(repeating: .init(status: 500, body: ""), count: 5) }
        let outcome = try await rig.session.logout()
        #expect(outcome == ChatGPTLogoutOutcome(hadSession: true, revocationConfirmed: false))
        #expect(mock.requests("/api/accounts/oauth/revoke").count == 3, "bounded")
        #expect(try await rig.session.currentRecord()?.hasTokens == false)
    }

    @Test func aRefusedRevocationIsNotRetried() async throws {
        let (mock, rig) = try await Self.signedIn()
        defer { mock.stop() }
        mock.configure { $0.revokeReplies = [.init(status: 400, body: #"{"error":"invalid_request"}"#)] }
        let outcome = try await rig.session.logout()
        #expect(!outcome.revocationConfirmed)
        #expect(mock.requests("/api/accounts/oauth/revoke").count == 1)
        #expect(rig.sleeper.recorded.isEmpty)
    }

    @Test func withoutARevocationEndpointSigningOutIsUnconfirmed() async throws {
        let (mock, rig) = try await Self.signedIn { $0.omitRevocation = true }
        defer { mock.stop() }
        let outcome = try await rig.session.logout()
        #expect(outcome == ChatGPTLogoutOutcome(hadSession: true, revocationConfirmed: false))
        #expect(try await rig.session.currentRecord()?.hasTokens == false)
    }

    @Test func signingOutWithoutASessionSendsNothing() async throws {
        let mock = try await MockSignInServer.start()
        defer { mock.stop() }
        let rig = SessionRig.make(mock)
        #expect(try await rig.session.logout() == ChatGPTLogoutOutcome(hadSession: false, revocationConfirmed: false))
        #expect(mock.server.requests.isEmpty)
    }

    @Test func signingOutWaitsForARunningRefreshAndRevokesTheNewToken() async throws {
        let (mock, rig) = try await Self.signedIn { $0.refreshDelay = 0.2 }
        defer { mock.stop() }
        mock.now.advance(3600)
        let session = rig.session
        let refreshing = Task { try await session.refresh() }
        try await waitUntil { mock.requests("/api/accounts/oauth/token").count == 2 }
        _ = try await session.logout()
        _ = try? await refreshing.value
        let revoked = MockSignInServer.form(try #require(mock.requests("/api/accounts/oauth/revoke").first).body)
        #expect(revoked["token"] == mock.snapshot.currentRefresh, "the rotated token, not the old one")
    }
}
