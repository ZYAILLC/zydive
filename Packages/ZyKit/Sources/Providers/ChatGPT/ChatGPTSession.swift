import AppCore
import Foundation

/// A model the signed-in account may use (from `GET /models`).
public struct ChatGPTModel: Hashable, Sendable {
    /// Sent as `model`.
    public let slug: String
    /// Shown in the interface.
    public let displayName: String

    public init(slug: String, displayName: String) {
        self.slug = slug
        self.displayName = displayName
    }

    public var modelInfo: ModelInfo {
        ModelInfo(
            vendor: ChatGPTEndpoints.apiVendorID, model: slug, displayName: displayName, seesImages: true,
            coordinates: .pixels)
    }
}

/// Which account a sign-in is for.
public enum ChatGPTLoginTarget: Hashable, Sendable {
    /// The current account again (its client id, `id_token_hint`,
    /// `login_hint`), else a registration kept from an unfinished sign-in,
    /// else a new registration.
    case automatic
    /// A new registration (`dynamic_agent_client`), for another account.
    case newAccount
    /// A saved account.
    case account(ChatGPTAccountKey)
    /// The current account again, asking the user to grant plan usage
    /// (`prompt=consent`); only when the user chose to enable it.
    case enablePlanUsage
}

public struct ChatGPTLoginOutcome: Hashable, Sendable {
    public let account: ChatGPTAccountSummary
    /// A new client registration: show the one-time "You're using your
    /// ChatGPT plan" explanation (when plan usage is enabled).
    public let newRegistration: Bool
    /// False: signed in, but the plan-usage scope was not granted
    /// (`ChatGPTStatus.planUsageNotEnabled`).
    public var planUsageEnabled: Bool { account.planUsageEnabled }
}

public struct ChatGPTLogoutOutcome: Hashable, Sendable {
    /// There were tokens to clear.
    public let hadSession: Bool
    /// The sign-in server confirmed the revocation. When false after a
    /// session, tell the user they can disconnect the app in ChatGPT's settings.
    public let revocationConfirmed: Bool
}

public enum ChatGPTRefreshOutcome: Hashable, Sendable {
    /// The access token is good for a while; nothing was sent.
    case notNeeded
    case refreshed
    /// Another process of the app refreshed it meanwhile.
    case byOtherProcess
}

/// Sign in with ChatGPT for one Mac: sign-in, the saved session, refresh,
/// sign-out, the model list, and the access token for model requests.
///
/// Every request goes through the provider transport: to the sign-in server
/// as vendor `chatgpt-signin` (no key), to the model API as vendor `chatgpt`
/// with this session as its credential source. So the consent gate applies,
/// redirects are never followed, and a request can only reach the two
/// configured addresses. Endpoints from the discovery document must lie
/// below the issuer; a saved record is used only with the issuer and model
/// API it came from.
///
/// Refreshing is single-flight: concurrent callers share one refresh, and a
/// file lock keeps two processes from rotating the same refresh token. A
/// forced refresh is honoured (it sends unless a refresh just happened) but
/// still respects `earliest_refresh_at` while the token works.
public actor ChatGPTSession: CredentialSource {
    public nonisolated let endpoints: ChatGPTEndpoints
    public nonisolated let store: ChatGPTStore
    nonisolated let consents: any ConsentChecking
    nonisolated let wire: any NetworkWire
    nonisolated let log: AppLog?
    nonisolated let now: @Sendable () -> Date
    nonisolated let sleep: @Sendable (Double) async throws -> Void
    nonisolated let refreshLock: RefreshFileLock?
    /// Sent once as `agent_name_hint` when registering.
    public nonisolated let agentName: String

    /// Refresh when the access token has less than this many seconds left.
    public static let refreshMargin: TimeInterval = 300
    /// Waits between revocation attempts (network errors and 5xx only).
    static let revokeBackoff: [Double] = [0.5, 2]
    /// Prefix of the codes the session's own failures carry through the transport.
    static let credentialCodePrefix = "chatgpt_"
    /// Refresh errors after which the token set cannot be used (official list).
    static let terminalRefreshErrors: Set<String> = [
        "invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
        "refresh_token_invalidated", "refresh_token_reused",
    ]
    static let bodyLimit = 1024 * 1024

    private var discovered: Discovery?
    private var inflight: InflightRefresh?
    private var nextRefreshID = 0
    private var pendingLogin: LoopbackListener?
    private var loginRunning = false
    private var stopped = false
    private var modelCache: (key: ChatGPTAccountKey, models: [ChatGPTModel])?
    /// Refresh requests sent to the token endpoint (for tests and diagnostics).
    public private(set) var refreshRequestsSent = 0

    /// - Parameters:
    ///   - refreshLockFile: the file two processes lock around a refresh;
    ///     nil for one process only.
    ///   - sleep: waits between revocation attempts; tests return at once.
    ///
    /// Not public: outside this module every session is built by `shared`,
    /// so none can leave out the shared refresh lock.
    init(
        endpoints: ChatGPTEndpoints = .production, store: ChatGPTStore = ChatGPTStore(), consents: any ConsentChecking,
        wire: any NetworkWire, log: AppLog? = nil, agentName: String = Brand.appName, refreshLockFile: URL? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.endpoints = endpoints
        self.store = store
        self.consents = consents
        self.wire = wire
        self.log = log
        self.agentName = agentName
        self.refreshLock = refreshLockFile.map(RefreshFileLock.init(url:))
        self.now = now
        self.sleep = sleep
    }

    /// The name of the refresh lock file in the data folder.
    public static let refreshLockName = "chatgpt-refresh.lock"

    /// The refresh lock file every session for this Mac's account shares:
    /// the app's settings, onboarding and tasks, and the bench tool. The
    /// refresh token rotates, so two sessions that refresh at once without
    /// it would send the same token twice; the second refresh is refused
    /// and signs the user out. Prepares the folder (0700).
    public static func sharedRefreshLockFile(in directory: DataDirectory = .standard()) -> URL? {
        guard let url = try? directory.file(refreshLockName) else { return nil }
        try? directory.prepare()
        return url
    }

    /// A session for this Mac's signed-in account, with the shared refresh
    /// lock. Every place that talks to ChatGPT builds its session here.
    public static func shared(
        consents: any ConsentChecking, wire: any NetworkWire, log: AppLog? = nil,
        directory: DataDirectory = .standard()
    ) -> ChatGPTSession {
        ChatGPTSession(consents: consents, wire: wire, log: log, refreshLockFile: sharedRefreshLockFile(in: directory))
    }

    /// The transport for the sign-in server: never adds a key.
    nonisolated var signInTransport: ProviderTransport {
        ProviderTransport(consents: consents, credentials: NoCredentials(), wire: wire, log: log)
    }

    /// The transport for the model API: adds this session's access token.
    public nonisolated var apiTransport: ProviderTransport {
        ProviderTransport(consents: consents, credentials: self, wire: wire, log: log)
    }

    /// A planner for `model` on the ChatGPT plan.
    public nonisolated func planner(for model: ChatGPTModel) -> ChatGPTPlanner {
        ChatGPTPlanner(info: model.modelInfo, session: self, sleep: sleep)
    }

    // MARK: state

    public func status() throws -> ChatGPTStatus {
        if loginRunning { return .signingIn }
        guard let record = try currentRecord() else { return .signedOut(remembered: nil) }
        if record.hasTokens {
            return record.planUsageEnabled ? .ready(record.summary) : .planUsageNotEnabled(record.summary)
        }
        if record.ended == .refreshRejected { return .signInRequired(record.summary) }
        return .signedOut(remembered: record.summary)
    }

    /// Saved accounts for this sign-in server and model API, newest first.
    public func accounts() throws -> [ChatGPTAccountSummary] {
        try keychain { try store.records(issuer: endpoints.issuerString) }
            .filter { $0.apiBase == endpoints.apiBase.normalized }
            .map(\.summary)
    }

    /// Makes a saved account the current one (no sign-in needed while its
    /// tokens are good). The model list is read again for it.
    public func use(_ key: ChatGPTAccountKey) throws {
        guard let record = try boundRecord(key) else { throw ChatGPTError(.notSignedIn) }
        try keychain { try store.setCurrent(record.key, issuer: endpoints.issuerString) }
        modelCache = nil
    }

    /// The current account's record, if it belongs to these endpoints.
    func currentRecord() throws -> ChatGPTRecord? {
        guard let key = try keychain({ try store.currentKey(issuer: endpoints.issuerString) }) else { return nil }
        return try boundRecord(key)
    }

    /// The record for `key`, only if it came from this issuer and model API.
    private func boundRecord(_ key: ChatGPTAccountKey) throws -> ChatGPTRecord? {
        guard let record = try keychain({ try store.record(key) }),
            record.issuer == endpoints.issuerString, record.apiBase == endpoints.apiBase.normalized
        else { return nil }
        return record
    }

    /// Keychain failures as `ChatGPTError(.keychain)` with the status only.
    private func keychain<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let error as KeychainError {
            throw ChatGPTError(.keychain, code: error.description)
        }
    }

    // MARK: discovery

    struct Discovery: Sendable {
        var authorizationEndpoint: URL
        var tokenPath: String
        var jwksPath: String
        var revocationPath: String?
        /// The server promises `iss` in the callback (RFC 9207).
        var issInCallback: Bool
    }

    /// The issuer's OpenID configuration, read once. Its issuer must be ours
    /// and every endpoint must lie below it.
    func discovery() async throws -> Discovery {
        if let discovered { return discovered }
        let (status, _, body) = try await send(.get, "/.well-known/openid-configuration", form: nil)
        guard status == 200, let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
            throw ChatGPTError(.discoveryFailed, code: "unreadable", status: status)
        }
        guard o["issuer"] as? String == endpoints.issuerString else {
            throw ChatGPTError(.discoveryFailed, code: "issuer")
        }
        func url(_ name: String) -> URL? { (o[name] as? String).flatMap(URL.init(string:)) }
        guard let authorize = url("authorization_endpoint"), endpoints.issuer.contains(authorize),
            let tokenPath = url("token_endpoint").flatMap(path(below:)),
            let jwksPath = url("jwks_uri").flatMap(path(below:))
        else { throw ChatGPTError(.discoveryFailed, code: "endpoint_outside_issuer") }
        if let methods = o["code_challenge_methods_supported"] as? [String], !methods.contains("S256") {
            throw ChatGPTError(.discoveryFailed, code: "no_s256")
        }
        var revocation: String?
        if let raw = url("revocation_endpoint") {
            guard let p = path(below: raw) else { throw ChatGPTError(.discoveryFailed, code: "endpoint_outside_issuer") }
            revocation = p
        }
        let d = Discovery(
            authorizationEndpoint: authorize, tokenPath: tokenPath, jwksPath: jwksPath, revocationPath: revocation,
            issInCallback: o["authorization_response_iss_parameter_supported"] as? Bool ?? false)
        discovered = d
        return d
    }

    /// `url` as a transport path below the issuer, or nil when it leaves it.
    nonisolated func path(below url: URL) -> String? {
        guard endpoints.issuer.contains(url),
            let c = URLComponents(url: url, resolvingAgainstBaseURL: false), c.percentEncodedFragment == nil
        else { return nil }
        var p = String(c.percentEncodedPath.dropFirst(endpoints.issuer.path.count))
        if p.isEmpty { p = "/" }
        if let q = c.percentEncodedQuery { p += "?" + q }
        return p
    }

    // MARK: sign-in

    /// Signs in through the system browser.
    ///
    /// Listens on 127.0.0.1 first, then opens the authorization page, then
    /// waits up to `timeout` for the callback (`cancelLogin()` or cancelling
    /// the task stops it). The callback is checked in order: `state`, the
    /// OAuth `error`, `iss`, the client id; then the code is exchanged, the
    /// ID token validated (RS256 by the issuer's keys, issuer, audience,
    /// expiry, nonce) and, for a saved account, its subject must be the same.
    /// Without the plan-usage scope the sign-in is kept but marked so.
    public func login(
        _ target: ChatGPTLoginTarget = .automatic, page: CallbackPage, timeout: Duration = .seconds(300),
        openBrowser: @Sendable (URL) async throws -> Void
    ) async throws -> ChatGPTLoginOutcome {
        guard !loginRunning else { throw ChatGPTError(.loginInProgress) }
        loginRunning = true
        defer {
            loginRunning = false
            pendingLogin = nil
        }
        do {
            let outcome = try await performLogin(target, page: page, timeout: timeout, openBrowser: openBrowser)
            await record("chatgpt_login", ["outcome": .code(outcome.planUsageEnabled ? "ready" : "plan_usage_not_enabled")])
            return outcome
        } catch {
            await record("chatgpt_login", ["outcome": .code("failed"), "reason": .code(Self.code(of: error))])
            throw error
        }
    }

    /// Stops a sign-in that waits for its callback.
    public func cancelLogin() {
        pendingLogin?.cancel()
    }

    private func performLogin(
        _ target: ChatGPTLoginTarget, page: CallbackPage, timeout: Duration,
        openBrowser: @Sendable (URL) async throws -> Void
    ) async throws -> ChatGPTLoginOutcome {
        let issuer = endpoints.issuerString
        let hostID = try keychain { try store.hostID() }

        // Which registration and which account.
        var existing: ChatGPTRecord?
        var consent = false
        switch target {
        case .automatic:
            existing = try currentRecord()
        case .newAccount:
            existing = nil
        case .account(let key):
            guard let r = try boundRecord(key) else { throw ChatGPTError(.notSignedIn) }
            existing = r
        case .enablePlanUsage:
            guard let r = try currentRecord() else { throw ChatGPTError(.notSignedIn) }
            existing = r
            consent = true
        }
        var clientID = existing?.clientID ?? ChatGPTEndpoints.dynamicClientID
        if existing == nil, target == .automatic, let kept = try keychain({ try store.registration(issuer: issuer) }) {
            clientID = kept
        }
        let registering = clientID == ChatGPTEndpoints.dynamicClientID

        let d = try await discovery()
        let state = RandomValue.token(bytes: 32)
        let nonce = RandomValue.token(bytes: 32)
        let pkce = PKCE()
        let listener: LoopbackListener
        let port: UInt16
        do {
            listener = try LoopbackListener(expectedState: state, page: page)
            pendingLogin = listener
            port = try await listener.start()
        } catch let failure as LoopbackFailure {
            throw ChatGPTError(failure == .cancelled ? .loginCancelled : .listenerFailed)
        } catch {
            throw ChatGPTError(.listenerFailed)
        }
        defer { listener.cancel() }
        let redirectURI = "http://127.0.0.1:\(port)\(ChatGPTEndpoints.callbackPath)"

        var params: [(String, String)] = [("client_id", clientID)]
        if registering { params.append(("agent_name_hint", agentName)) }
        params += [
            ("ext_agent_host_id", hostID), ("response_type", "code"), ("redirect_uri", redirectURI),
            ("scope", ChatGPTEndpoints.scopes), ("resource", endpoints.resource), ("state", state),
            ("nonce", nonce), ("code_challenge", pkce.challenge), ("code_challenge_method", "S256"),
        ]
        if let existing, !registering {
            if let hint = existing.idToken { params.append(("id_token_hint", hint.raw)) }
            if let email = existing.email { params.append(("login_hint", email)) }
        }
        if consent { params.append(("prompt", "consent")) }
        let authorizeURL = Self.authorizeURL(d.authorizationEndpoint, params)

        do {
            try await openBrowser(authorizeURL)
        } catch is CancellationError {
            throw ChatGPTError(.loginCancelled)
        } catch {
            throw ChatGPTError(.browserFailed)
        }
        let items: [URLQueryItem]
        do {
            items = try await listener.wait(timeout: timeout)
        } catch let failure as LoopbackFailure {
            switch failure {
            case .timedOut: throw ChatGPTError(.loginTimedOut)
            case .cancelled: throw ChatGPTError(.loginCancelled)
            case .failed: throw ChatGPTError(.listenerFailed)
            }
        }
        if Task.isCancelled { throw ChatGPTError(.loginCancelled) }

        // 1. state, before anything else.
        let names = items.map(\.name)
        for name in ["state", "code", "iss", "client_id", "error", "scope"] where names.filter({ $0 == name }).count > 1 {
            throw ChatGPTError(.stateMismatch, code: "duplicate_\(name)")
        }
        let q = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        guard let returnedState = q["state"], Self.constantTimeEqual(returnedState, state) else {
            throw ChatGPTError(.stateMismatch)
        }
        // 2. the OAuth error: nothing is exchanged.
        if let error = q["error"] { throw ChatGPTError(.authorizationDenied, code: error) }
        // 3. the issuer (RFC 9207).
        if let iss = q["iss"] {
            guard iss == issuer else { throw ChatGPTError(.issuerMismatch) }
        } else if d.issInCallback {
            throw ChatGPTError(.issuerMismatch, code: "missing_iss")
        }
        // 4. the client id.
        if registering {
            guard let issued = q["client_id"], !issued.isEmpty, issued != ChatGPTEndpoints.dynamicClientID,
                issued.utf8.count <= 256
            else { throw ChatGPTError(.registrationIncomplete) }
            clientID = issued
            // Kept at once: a failed exchange signs in again with it.
            try keychain { try store.setRegistration(issued, issuer: issuer) }
        } else if let returned = q["client_id"], returned != clientID {
            throw ChatGPTError(.clientIDMismatch)
        }
        guard let code = q["code"], !code.isEmpty else { throw ChatGPTError(.missingCode) }

        // Exchange the code.
        let (status, _, body) = try await send(
            .post, d.tokenPath,
            form: [
                ("grant_type", "authorization_code"), ("client_id", clientID), ("code", code),
                ("code_verifier", pkce.verifier), ("redirect_uri", redirectURI), ("resource", endpoints.resource),
            ])
        guard status == 200 else {
            let oauth = Self.oauthErrorCode(body)
            if oauth == "invalid_client" {
                try dropRegistration(clientID)
                throw ChatGPTError(.invalidClient, code: oauth, status: status)
            }
            throw ChatGPTError(.tokenExchangeFailed, code: oauth ?? "http_\(status)", status: status)
        }
        guard let tokens = TokenResponse(body) else { throw ChatGPTError(.badTokenResponse) }
        guard let idToken = tokens.idToken else { throw ChatGPTError(.badTokenResponse, code: "no_id_token") }
        guard let refreshToken = tokens.refreshToken else {
            throw ChatGPTError(.badTokenResponse, code: "no_refresh_token")
        }

        // Validate the ID token with the issuer's published keys.
        let (keyStatus, _, keySet) = try await send(.get, d.jwksPath, form: nil)
        guard keyStatus == 200 else { throw ChatGPTError(.idTokenInvalid, code: "jwks_unavailable", status: keyStatus) }
        let claims: IDTokenClaims
        do {
            claims = try IDTokenVerifier.verify(
                idToken.raw, keySet: keySet, issuer: issuer, clientID: clientID, nonce: nonce, now: now())
        } catch {
            throw ChatGPTError(.idTokenInvalid, code: error.rawValue)
        }
        if let existing, existing.subject != claims.subject { throw ChatGPTError(.accountMismatch) }

        let granted = Set((tokens.scope ?? q["scope"] ?? "").split(separator: " ").map(String.init))
        let previous = try boundRecord(ChatGPTAccountKey(clientID: clientID, subject: claims.subject))
        let record = ChatGPTRecord(
            email: claims.email ?? previous?.email, issuer: issuer, apiBase: endpoints.apiBase.normalized,
            subject: claims.subject, clientID: clientID, hostID: hostID, idToken: idToken,
            accessToken: tokens.accessToken, refreshToken: refreshToken, tokenType: tokens.tokenType ?? "Bearer",
            expiresIn: tokens.expiresIn ?? 3600, scopes: granted.sorted(), savedAt: now(),
            earliestRefreshAt: tokens.earliestRefreshAt, planUsageEnabled: granted.contains(ChatGPTEndpoints.planScope),
            ended: nil)
        try await locked {
            try keychain {
                try store.save(record)
                try store.setCurrent(record.key, issuer: issuer)
                try store.setRegistration(clientID, issuer: issuer)
            }
        }
        modelCache = nil
        return ChatGPTLoginOutcome(account: record.summary, newRegistration: registering)
    }

    /// The authorization address with every value percent-encoded.
    static func authorizeURL(_ endpoint: URL, _ params: [(String, String)]) -> URL {
        // The endpoint passed the address check, so it has components.
        var c = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        let extra = FormEncoding.encode(params)
        c.percentEncodedQuery = c.percentEncodedQuery.map { $0 + "&" + extra } ?? extra
        return c.url!
    }

    static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8)
        let y = Array(b.utf8)
        guard x.count == y.count else { return false }
        return zip(x, y).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    /// Forgets a client id the sign-in server no longer knows, with its
    /// records, so the next sign-in registers anew.
    private func dropRegistration(_ clientID: String) throws {
        let issuer = endpoints.issuerString
        try keychain {
            if try store.registration(issuer: issuer) == clientID { try store.setRegistration(nil, issuer: issuer) }
            if let current = try store.currentKey(issuer: issuer), current.clientID == clientID {
                try store.setCurrent(nil, issuer: issuer)
            }
            for r in try store.records(issuer: issuer) where r.clientID == clientID { try store.remove(r.key) }
        }
        modelCache = nil
    }

    // MARK: refresh

    private struct InflightRefresh {
        let id: Int
        let task: Task<(ChatGPTRecord, ChatGPTRefreshOutcome), any Error>
    }

    /// Refreshes the current account's tokens when they are near expiry, or
    /// at once with `force` (unless `earliest_refresh_at` has not passed and
    /// the token still works). Concurrent calls share one request.
    @discardableResult
    public func refresh(force: Bool = false) async throws -> ChatGPTRefreshOutcome {
        try await refreshRecord(force: force).1
    }

    func refreshRecord(force: Bool) async throws -> (ChatGPTRecord, ChatGPTRefreshOutcome) {
        while true {
            if let current = inflight {
                let result = try await current.task.value
                // A refresh that sent satisfies everyone; one that found
                // nothing to do does not satisfy a forced caller.
                if !force || result.1 != .notNeeded { return result }
                if inflight?.id == current.id { inflight = nil }
                continue
            }
            nextRefreshID += 1
            let id = nextRefreshID
            let task = Task { try await self.performRefresh(force: force) }
            inflight = InflightRefresh(id: id, task: task)
            defer { if inflight?.id == id { inflight = nil } }
            return try await task.value
        }
    }

    private func performRefresh(force: Bool) async throws -> (ChatGPTRecord, ChatGPTRefreshOutcome) {
        guard !stopped, let r0 = try currentRecord() else { throw ChatGPTError(.notSignedIn) }
        guard r0.hasTokens else {
            throw ChatGPTError(r0.ended == .refreshRejected ? .signInRequired : .notSignedIn)
        }
        let t = now()
        let expired = r0.expiresAt.map { $0 <= t } ?? true
        let nearExpiry = r0.expiresAt.map { $0.timeIntervalSince(t) <= Self.refreshMargin } ?? true
        let tooEarly = r0.earliestRefreshAt.map { t < $0 } ?? false
        if !force {
            if !nearExpiry || (tooEarly && !expired) { return (r0, .notNeeded) }
        } else if tooEarly && !expired {
            throw ChatGPTError(.refreshTooEarly)
        }

        return try await locked {
            // Another process may have refreshed while we waited for the lock.
            guard let r1 = try boundRecord(r0.key), r1.hasTokens, let refreshToken = r1.refreshToken else {
                throw ChatGPTError(.signInRequired)
            }
            if r1.refreshToken != r0.refreshToken { return (r1, .byOtherProcess) }

            let d = try await discovery()
            refreshRequestsSent += 1
            let (status, _, body): (Int, [String: String], Data)
            do {
                (status, _, body) = try await send(
                    .post, d.tokenPath,
                    form: [
                        ("grant_type", "refresh_token"), ("client_id", r1.clientID),
                        ("refresh_token", refreshToken.raw), ("resource", endpoints.resource),
                    ])
            } catch let e as ChatGPTError where e.reason == .network {
                await record("chatgpt_refresh", ["outcome": .code("failed"), "reason": .code("network")])
                throw ChatGPTError(.refreshFailed, code: "network")
            }
            guard status == 200 else {
                let oauth = Self.oauthErrorCode(body)
                if let oauth, Self.terminalRefreshErrors.contains(oauth) {
                    try keychain { try store.save(r1.clearingTokens(.refreshRejected, keepIDToken: true, at: now())) }
                    modelCache = nil
                    await record("chatgpt_refresh", ["outcome": .code("rejected"), "reason": .code(oauth)])
                    throw ChatGPTError(.signInRequired, code: oauth, status: status)
                }
                if oauth == "invalid_client" {
                    try dropRegistration(r1.clientID)
                    await record("chatgpt_refresh", ["outcome": .code("rejected"), "reason": .code("invalid_client")])
                    throw ChatGPTError(.invalidClient, code: oauth, status: status)
                }
                await record("chatgpt_refresh", ["outcome": .code("failed"), "status": .int(status)])
                throw ChatGPTError(.refreshFailed, code: oauth ?? "http_\(status)", status: status)
            }
            guard let tokens = TokenResponse(body) else {
                throw ChatGPTError(.refreshFailed, code: "bad_token_response", status: status)
            }
            // Access token, expiry, scopes and the rotating refresh token, together.
            var r2 = r1
            r2.accessToken = tokens.accessToken
            if let rt = tokens.refreshToken { r2.refreshToken = rt }
            if let id = tokens.idToken, IDTokenVerifier.unverifiedSubject(id.raw) == r1.subject { r2.idToken = id }
            r2.tokenType = tokens.tokenType ?? "Bearer"
            r2.expiresIn = tokens.expiresIn ?? 3600
            r2.earliestRefreshAt = tokens.earliestRefreshAt
            if let scope = tokens.scope {
                r2.scopes = Set(scope.split(separator: " ").map(String.init)).sorted()
                r2.planUsageEnabled = r2.scopes.contains(ChatGPTEndpoints.planScope)
            }
            r2.savedAt = now()
            r2.ended = nil
            try keychain { try store.save(r2) }
            await record("chatgpt_refresh", ["outcome": .code("refreshed")])
            return (r2, .refreshed)
        }
    }

    /// Runs `body` holding the cross-process refresh lock, when there is one.
    private func locked<T: Sendable>(_ body: () async throws -> T) async throws -> T {
        guard let refreshLock else { return try await body() }
        let fd: Int32
        do {
            fd = try await refreshLock.acquire()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ChatGPTError(.refreshFailed, code: "lock")
        }
        defer { RefreshFileLock.release(fd) }
        return try await body()
    }

    /// The access token for a model request: refreshed first when near
    /// expiry. A refresh that fails for a passing reason while the token
    /// still works keeps the token.
    func validAccessToken() async throws -> TokenValue {
        guard !stopped else { throw ChatGPTError(.notSignedIn) }
        var record: ChatGPTRecord
        do {
            record = try await refreshRecord(force: false).0
        } catch let e as ChatGPTError where e.reason == .refreshFailed || e.reason == .network {
            guard let r = try currentRecord(), r.hasTokens, let exp = r.expiresAt, exp > now() else { throw e }
            record = r
        }
        guard !stopped, let token = record.accessToken else { throw ChatGPTError(.notSignedIn) }
        guard record.planUsageEnabled else { throw ChatGPTError(.planUsageNotEnabled) }
        return token
    }

    /// Checks that a model request can go out now (signed in, plan usage
    /// granted, a working token), refreshing first if needed.
    public func prepareForRequest() async throws {
        _ = try await validAccessToken()
    }

    /// For the model API transport only: the access token as a `Secret`.
    /// Failures become `ProviderError`s carrying the session's reason, so
    /// the planner can tell them apart.
    public func credential(for vendor: String) async throws -> Secret? {
        guard vendor == ChatGPTEndpoints.apiVendorID else { return nil }
        do {
            let token = try await validAccessToken()
            return try Secret(token.raw)
        } catch let e as ChatGPTError {
            let kind: ProviderError.Kind = e.plannerFailure == .network ? .network : .unauthorized
            throw ProviderError(kind, code: Self.credentialCodePrefix + e.reason.rawValue)
        } catch is Secret.Problem {
            throw ProviderError(.unauthorized, code: Self.credentialCodePrefix + ChatGPTError.Reason.signInRequired.rawValue)
        }
    }

    // MARK: sign-out

    /// Signs out the current account: stops its requests, revokes the
    /// refresh token at the issuer's revocation endpoint (retrying network
    /// errors and 5xx), then clears the tokens and the ID token. The client
    /// registration, the account mapping and the host id stay.
    public func logout() async throws -> ChatGPTLogoutOutcome {
        stopped = true
        defer { stopped = false }
        // Let a running refresh finish, so the newest refresh token is revoked.
        if let current = inflight { _ = try? await current.task.value }
        modelCache = nil
        guard let r = try currentRecord(), r.hasTokens, let refreshToken = r.refreshToken else {
            await record("chatgpt_logout", ["had_session": .bool(false)])
            return ChatGPTLogoutOutcome(hadSession: false, revocationConfirmed: false)
        }
        var confirmed = false
        if let d = try? await discovery(), let path = d.revocationPath {
            for attempt in 0...Self.revokeBackoff.count {
                var retry = false
                do {
                    let (status, _, _) = try await send(
                        .post, path,
                        form: [
                            ("token", refreshToken.raw), ("token_type_hint", "refresh_token"), ("client_id", r.clientID),
                        ])
                    if status == 200 {
                        confirmed = true
                    } else {
                        retry = status >= 500
                    }
                } catch let e as ChatGPTError where e.reason == .network {
                    retry = true
                } catch {
                    retry = false
                }
                guard retry, attempt < Self.revokeBackoff.count else { break }
                do { try await sleep(Self.revokeBackoff[attempt]) } catch { break }
            }
        }
        try keychain { try store.save(r.clearingTokens(.signedOut, keepIDToken: false, at: now())) }
        await record("chatgpt_logout", ["had_session": .bool(true), "revoked": .bool(confirmed)])
        return ChatGPTLogoutOutcome(hadSession: true, revocationConfirmed: confirmed)
    }

    // MARK: models

    /// The models the current account may use, in the server's order: only
    /// `visibility == "list"`. Read once per account.
    public func models() async throws -> [ChatGPTModel] {
        try await prepareForRequest()
        guard let record = try currentRecord() else { throw ChatGPTError(.notSignedIn) }
        if let cache = modelCache, cache.key == record.key { return cache.models }
        let request = ProviderRequest(method: .get, path: "/models", headers: ["Accept": "application/json"], carries: [], timeout: 30)
        let response: WireResponse
        do {
            response = try await apiTransport.send(request, to: endpoints.apiVendor)
        } catch {
            throw Self.planError(ProviderError.wrap(error))
        }
        let body = try await Self.collect(response.body)
        guard response.status == 200 else {
            throw Self.planError(ProviderError.http(status: response.status, headers: response.headers, body: body))
        }
        guard let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
            let list = o["models"] as? [[String: Any]]
        else { throw ProviderError(.badReply, code: "models_unreadable") }
        let models = list.compactMap { m -> ChatGPTModel? in
            guard m["visibility"] as? String == "list", let slug = m["slug"] as? String, !slug.isEmpty else { return nil }
            let name = (m["display_name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? slug
            return ChatGPTModel(slug: slug, displayName: name)
        }
        if (try? currentRecord())?.key == record.key { modelCache = (record.key, models) }
        return models
    }

    /// The ChatGPT meaning of a model API error, if any.
    static func planError(_ error: any Error) -> any Error {
        if let p = error as? ProviderError, let c = ChatGPTError.classify(p) { return c }
        return error
    }

    // MARK: requests to the sign-in server

    enum Method { case get, post }

    /// One request to the sign-in server: status, headers, body (at most 1 MiB).
    private func send(_ method: Method, _ path: String, form: [(String, String)]?) async throws
        -> (Int, [String: String], Data)
    {
        var headers = ["Accept": "application/json"]
        var body: Data?
        if let form {
            headers["Content-Type"] = "application/x-www-form-urlencoded"
            body = Data(FormEncoding.encode(form).utf8)
        }
        let request = ProviderRequest(
            method: method == .get ? .get : .post, path: path, headers: headers, body: body, carries: [], timeout: 30)
        do {
            let response = try await signInTransport.send(request, to: endpoints.signInVendor)
            return (response.status, response.headers, try await Self.collect(response.body))
        } catch let refusal as TransportRefusal {
            throw refusal
        } catch let e as ChatGPTError {
            throw e
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw ChatGPTError(.network, code: (error as? URLError).map { "url_\(-$0.code.rawValue)" })
        }
    }

    static func collect(_ body: AsyncThrowingStream<Data, any Error>) async throws -> Data {
        var data = Data()
        for try await chunk in body {
            data.append(chunk.prefix(bodyLimit - data.count))
            if data.count >= bodyLimit { break }
        }
        return data
    }

    /// The OAuth error code of a token-endpoint answer (`{"error":"..."}`
    /// or `{"error":{"code":"..."}}`).
    static func oauthErrorCode(_ body: Data) -> String? {
        guard let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { return nil }
        if let text = o["error"] as? String, !text.isEmpty { return text }
        if let inner = o["error"] as? [String: Any] { return (inner["code"] as? String) ?? (inner["type"] as? String) }
        return nil
    }

    private func record(_ kind: String, _ fields: [String: LogValue]) async {
        await log?.event(kind, fields)
    }

    static func code(of error: any Error) -> String {
        switch error {
        case let e as ChatGPTError: e.reason.rawValue
        case let r as TransportRefusal: r.code
        case is CancellationError: "cancelled"
        default: "error"
        }
    }
}

/// A token endpoint answer.
struct TokenResponse {
    var accessToken: TokenValue
    var refreshToken: TokenValue?
    var idToken: TokenValue?
    var tokenType: String?
    var expiresIn: Int?
    var scope: String?
    var earliestRefreshAt: Date?

    init?(_ body: Data) {
        guard let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
            let access = o["access_token"] as? String, !access.isEmpty
        else { return nil }
        func token(_ name: String) -> TokenValue? {
            (o[name] as? String).flatMap { $0.isEmpty ? nil : TokenValue($0) }
        }
        accessToken = TokenValue(access)
        refreshToken = token("refresh_token")
        idToken = token("id_token")
        tokenType = o["token_type"] as? String
        expiresIn = (o["expires_in"] as? NSNumber)?.intValue ?? (o["expires_in"] as? String).flatMap { Int($0) }
        scope = o["scope"] as? String
        earliestRefreshAt = Self.date(o["earliest_refresh_at"])
    }

    /// Unix seconds (or milliseconds), or an ISO 8601 text: the docs name
    /// the field without its format.
    static func date(_ value: Any?) -> Date? {
        if let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
            let v = n.doubleValue
            return Date(timeIntervalSince1970: v > 100_000_000_000 ? v / 1000 : v)
        }
        guard let text = value as? String else { return nil }
        if let v = Double(text) { return date(NSNumber(value: v)) }
        let plain = ISO8601DateFormatter()
        if let d = plain.date(from: text) { return d }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text)
    }
}

/// No key for the sign-in server.
struct NoCredentials: CredentialSource {
    func credential(for vendor: String) async throws -> Secret? { nil }
}
