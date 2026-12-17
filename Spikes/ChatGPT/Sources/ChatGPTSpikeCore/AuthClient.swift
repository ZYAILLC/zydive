import Foundation

public struct Discovery: Sendable {
    public var issuer: String
    public var authorizationEndpoint: URL
    public var tokenEndpoint: URL
    public var jwksURI: URL
    public var revocationEndpoint: URL?
}

struct TokenResponse: Decodable {
    var access_token: String
    var refresh_token: String?
    var id_token: String?
    var token_type: String?
    var expires_in: Int?
    var scope: String?
    var earliest_refresh_at: Date?

    enum CodingKeys: String, CodingKey {
        case access_token, refresh_token, id_token, token_type, expires_in, scope, earliest_refresh_at
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        access_token = try c.decode(String.self, forKey: .access_token)
        refresh_token = try c.decodeIfPresent(String.self, forKey: .refresh_token)
        id_token = try c.decodeIfPresent(String.self, forKey: .id_token)
        token_type = try c.decodeIfPresent(String.self, forKey: .token_type)
        expires_in = try c.decodeIfPresent(Int.self, forKey: .expires_in)
        scope = try c.decodeIfPresent(String.self, forKey: .scope)
        // The docs name the field but not its format: accept Unix seconds or ISO 8601.
        if let n = try? c.decodeIfPresent(Double.self, forKey: .earliest_refresh_at) {
            earliest_refresh_at = Date(timeIntervalSince1970: n)
        } else if let str = try? c.decodeIfPresent(String.self, forKey: .earliest_refresh_at) {
            earliest_refresh_at = ISO8601DateFormatter().date(from: str)
        }
    }
}

public enum RefreshOutcome: Sendable {
    case notNeeded, refreshed, byOtherProcess
}

public struct LoginResult: Sendable {
    public var record: CredentialRecord
    public var newRegistration: Bool
}

/// Sign in with ChatGPT for open-source apps: login, refresh, logout.
public actor AuthClient {
    public static let dynamicClientID = "dynamic_agent_client"
    public static let scopes = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
    public static let planScope = "chatgpt.tokens.use.direct"
    /// Refresh errors after which the token set is unusable (official list).
    static let terminalRefreshErrors: Set<String> = [
        "invalid_grant", "invalid_refresh_token", "token_expired",
        "refresh_token_expired", "refresh_token_invalidated", "refresh_token_reused",
    ]

    public nonisolated let endpoints: Endpoints
    public nonisolated let keychain: Keychain
    let lockFile: URL
    private var cachedDiscovery: Discovery?
    private var inflight: InflightRefresh?
    public private(set) var refreshNetworkCalls = 0

    public init(endpoints: Endpoints, keychain: Keychain, lockFile: URL) {
        self.endpoints = endpoints
        self.keychain = keychain
        self.lockFile = lockFile
    }

    var issuerString: String {
        var s = endpoints.issuer.absoluteString
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    public func discovery() async throws -> Discovery {
        if let d = cachedDiscovery { return d }
        let url = URL(string: issuerString + "/.well-known/openid-configuration")!
        let (data, resp) = try await HTTP.get(url)
        guard resp.statusCode == 200,
              let o = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let iss = o["issuer"] as? String, iss == issuerString,
              let a = (o["authorization_endpoint"] as? String).flatMap(URL.init(string:)),
              let t = (o["token_endpoint"] as? String).flatMap(URL.init(string:)),
              let j = (o["jwks_uri"] as? String).flatMap(URL.init(string:)),
              [a, t, j].allSatisfy(Endpoints.allowed)
        else { throw SpikeError("discovery_failed", "bad openid-configuration", httpStatus: resp.statusCode) }
        let r = (o["revocation_endpoint"] as? String).flatMap(URL.init(string:)).flatMap { Endpoints.allowed($0) ? $0 : nil }
        let d = Discovery(issuer: iss, authorizationEndpoint: a, tokenEndpoint: t, jwksURI: j, revocationEndpoint: r)
        cachedDiscovery = d
        return d
    }

    // MARK: login

    /// The authorization request exactly as the official sign-in page lists it.
    public static func authorizeURL(endpoint: URL, clientID: String, agentName: String?, hostID: String,
                                    redirectURI: String, state: String, nonce: String, challenge: String,
                                    idTokenHint: String? = nil, loginHint: String? = nil) -> URL {
        var params: [(String, String)] = [("client_id", clientID)]
        if let agentName { params.append(("agent_name_hint", agentName)) } // registration only
        params += [
            ("ext_agent_host_id", hostID),
            ("response_type", "code"),
            ("redirect_uri", redirectURI),
            ("scope", scopes),
            ("resource", Endpoints.resource),
            ("state", state),
            ("nonce", nonce),
            ("code_challenge", challenge),
            ("code_challenge_method", "S256"),
        ]
        if let idTokenHint { params.append(("id_token_hint", idTokenHint)) }
        if let loginHint { params.append(("login_hint", loginHint)) }
        var comps = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        comps.percentEncodedQuery = String(decoding: HTTP.formBody(params), as: UTF8.self)
        return comps.url!
    }

    public func login(agentName: String, timeout: TimeInterval,
                      openBrowser: @Sendable (URL) async throws -> Void) async throws -> LoginResult {
        let hostID = try keychain.hostID()
        let existing = try keychain.loadRecord().flatMap { $0.issuer == issuerString ? $0 : nil }
        let isNew = existing == nil
        let requestClientID = existing?.client_id ?? Self.dynamicClientID
        let d = try await discovery()

        let state = RandomValue.token(bytes: 24)
        let nonce = RandomValue.token(bytes: 24)
        let pkce = PKCE()
        let server = try LoopbackCallbackServer(expectedState: state)
        let port = try await server.start() // listen before opening the browser
        let redirectURI = "http://127.0.0.1:\(port)\(LoopbackCallbackServer.path)"

        let authorizeURL = Self.authorizeURL(
            endpoint: d.authorizationEndpoint, clientID: requestClientID, agentName: isNew ? agentName : nil,
            hostID: hostID, redirectURI: redirectURI, state: state, nonce: nonce, challenge: pkce.challenge,
            idTokenHint: existing?.id_token, loginHint: existing?.email)

        do {
            try await openBrowser(authorizeURL)
        } catch {
            server.stop()
            throw error
        }
        let callback = try await server.waitForCallback(timeout: timeout)
        let q = Dictionary((callback.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })

        // 1. state first, 2. OAuth error, 3. issuer (RFC 9207), 4. client_id.
        guard q["state"] == state else { throw SpikeError("state_mismatch", "callback state does not match") }
        if let err = q["error"] { throw SpikeError(err, q["error_description"] ?? "") }
        if let iss = q["iss"], iss != issuerString { throw SpikeError("issuer_mismatch", "callback iss differs") }
        guard let code = q["code"], !code.isEmpty else { throw SpikeError("missing_code") }
        let clientID: String
        if isNew {
            guard let issued = q["client_id"], !issued.isEmpty, issued != Self.dynamicClientID else {
                throw SpikeError("registration_incomplete", "callback did not return an issued client_id")
            }
            clientID = issued
        } else {
            if let returned = q["client_id"], returned != requestClientID {
                throw SpikeError("client_id_mismatch", "callback returned a different client_id")
            }
            clientID = requestClientID
        }

        let (data, resp) = try await HTTP.postForm(d.tokenEndpoint, [
            ("grant_type", "authorization_code"),
            ("client_id", clientID),
            ("code", code),
            ("code_verifier", pkce.verifier),
            ("redirect_uri", redirectURI),
            ("resource", Endpoints.resource),
        ])
        guard resp.statusCode == 200 else { throw SpikeError.fromHTTP(status: resp.statusCode, body: data, requestID: HTTP.requestID(resp)) }
        let tok: TokenResponse
        do { tok = try JSONDecoder().decode(TokenResponse.self, from: data) } catch { throw SpikeError("bad_token_response") }
        guard let idToken = tok.id_token else { throw SpikeError("missing_id_token") }

        let (jwks, jr) = try await HTTP.get(d.jwksURI)
        guard jr.statusCode == 200 else { throw SpikeError("jwks_failed", httpStatus: jr.statusCode) }
        let claims: IDTokenClaims
        do {
            claims = try IDTokenValidator.validate(idToken, jwks: jwks, issuer: issuerString, clientID: clientID, nonce: nonce)
        } catch let e as IDTokenError {
            throw SpikeError(e.code)
        }
        if let prev = existing?.subject, prev != claims.sub { throw SpikeError(IDTokenError.subjectChanged.code) }

        let scopes = (tok.scope ?? q["scope"] ?? "").split(separator: " ").map(String.init).sorted()
        var record = CredentialRecord(
            email: claims.email, issuer: issuerString, subject: claims.sub, client_id: clientID,
            ext_agent_host_id: hostID, id_token: idToken, access_token: tok.access_token,
            refresh_token: tok.refresh_token, token_type: tok.token_type ?? "Bearer", expires_in: tok.expires_in ?? 3600,
            scopes: scopes, saved_at: Date(), plan_usage_enabled: scopes.contains(Self.planScope),
            earliest_refresh_at: tok.earliest_refresh_at)

        guard record.plan_usage_enabled else {
            // Keep the registration and identity, not usable tokens.
            let keepID = record.id_token
            record.clearTokens()
            record.id_token = keepID
            try keychain.saveRecord(record)
            throw SpikeError("plan_usage_not_enabled", L10n.t("login.planDisabled"))
        }
        guard record.refresh_token != nil else { throw SpikeError("missing_refresh_token") }
        // Same non-blocking acquire as refresh: never park the actor's thread in flock.
        let fd = try await FileLock.acquire(lockFile)
        defer { FileLock.release(fd) }
        try keychain.saveRecord(record)
        return LoginResult(record: record, newRegistration: isNew)
    }

    // MARK: refresh (single-flight in process, file lock across processes)

    private typealias RefreshTask = Task<(CredentialRecord, RefreshOutcome), Error>

    private struct InflightRefresh {
        var force: Bool
        var ignoreEarliest: Bool
        var task: RefreshTask
    }

    /// Callers with the same `force` / `ignoreEarliest` share one in-flight
    /// refresh. A caller with different flags waits for the in-flight one to
    /// finish and then runs its own, so its flags are never silently dropped
    /// (a forced refresh still happens after a non-forced one returned
    /// `notNeeded`).
    public func refresh(force: Bool, ignoreEarliest: Bool = false) async throws -> (CredentialRecord, RefreshOutcome) {
        while let cur = inflight {
            if cur.force == force && cur.ignoreEarliest == ignoreEarliest { return try await cur.task.value }
            _ = try? await cur.task.value
            clearInflight(cur.task)
            try Task.checkCancellation()
        }
        let t = RefreshTask { try await self.performRefresh(force: force, ignoreEarliest: ignoreEarliest) }
        inflight = InflightRefresh(force: force, ignoreEarliest: ignoreEarliest, task: t)
        defer { clearInflight(t) }
        return try await t.value
    }

    /// Clears the in-flight slot only if it still holds `task`, never a newer refresh.
    private func clearInflight(_ task: RefreshTask) {
        if inflight?.task == task { inflight = nil }
    }

    private func performRefresh(force: Bool, ignoreEarliest: Bool) async throws -> (CredentialRecord, RefreshOutcome) {
        guard let r0 = try keychain.loadRecord(), r0.hasTokens else { throw SpikeError("not_signed_in") }
        let tooEarly = (r0.earliest_refresh_at?.timeIntervalSinceNow ?? 0) > 0
        if !force {
            if let exp = r0.expiresAt, exp.timeIntervalSinceNow > 300 { return (r0, .notNeeded) }
            if tooEarly, let exp = r0.expiresAt, exp.timeIntervalSinceNow > 0 { return (r0, .notNeeded) }
        } else if tooEarly && !ignoreEarliest {
            throw SpikeError("refresh_too_early", "earliest_refresh_at is \(ISO8601DateFormatter().string(from: r0.earliest_refresh_at!)); wait or pass --ignore-earliest")
        }

        let fd = try await FileLock.acquire(lockFile)
        defer { FileLock.release(fd) }
        guard var r1 = try keychain.loadRecord(), r1.hasTokens else { throw SpikeError("not_signed_in") }
        if r1.refresh_token != r0.refresh_token { return (r1, .byOtherProcess) }

        let d = try await discovery()
        refreshNetworkCalls += 1
        let (data, resp) = try await HTTP.postForm(d.tokenEndpoint, [
            ("grant_type", "refresh_token"),
            ("client_id", r1.client_id),
            ("refresh_token", r1.refresh_token!),
            ("resource", Endpoints.resource),
        ])
        guard resp.statusCode == 200 else {
            var err = SpikeError.fromHTTP(status: resp.statusCode, body: data, requestID: HTTP.requestID(resp))
            if Self.terminalRefreshErrors.contains(err.code) {
                r1.clearTokens() // keep client_id and host id
                try keychain.saveRecord(r1)
                err.message = "login required; tokens cleared, client registration kept"
            }
            throw err
        }
        guard let tok = try? JSONDecoder().decode(TokenResponse.self, from: data) else { throw SpikeError("bad_token_response") }
        // Replace access token, expiry, scopes and rotating refresh token together.
        r1.access_token = tok.access_token
        if let rt = tok.refresh_token { r1.refresh_token = rt }
        if let it = tok.id_token { r1.id_token = it }
        r1.token_type = tok.token_type ?? "Bearer"
        r1.expires_in = tok.expires_in ?? 3600
        r1.earliest_refresh_at = tok.earliest_refresh_at
        if let s = tok.scope { r1.scopes = s.split(separator: " ").map(String.init).sorted() }
        r1.plan_usage_enabled = r1.scopes.contains(Self.planScope)
        r1.saved_at = Date()
        try keychain.saveRecord(r1)
        return (r1, .refreshed)
    }

    /// An access token valid for at least 5 more minutes.
    public func validAccessToken() async throws -> String {
        let (r, _) = try await refresh(force: false)
        guard r.plan_usage_enabled, let t = r.access_token else { throw SpikeError("plan_usage_not_enabled", L10n.t("login.planDisabled")) }
        return t
    }

    // MARK: logout

    /// Returns true when remote revocation was confirmed.
    public func logout() async throws -> Bool? {
        guard var r = try keychain.loadRecord(), r.hasTokens, let rt = r.refresh_token else { return nil }
        var confirmed = false
        if let endpoint = try? await discovery().revocationEndpoint {
            for attempt in 0..<3 {
                do {
                    let (_, resp) = try await HTTP.postForm(endpoint, [
                        ("token", rt), ("token_type_hint", "refresh_token"), ("client_id", r.client_id),
                    ])
                    if resp.statusCode == 200 { confirmed = true; break }
                    if resp.statusCode < 500 { break }
                } catch {}
                try? await Task.sleep(for: .milliseconds(300 << attempt))
            }
        }
        r.clearTokens()
        try keychain.saveRecord(r)
        return confirmed
    }
}

/// Advisory lock so two processes never refresh the same rotating token at once.
enum FileLock {
    static func open(_ url: URL) throws -> Int32 {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = Darwin.open(url.path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { throw SpikeError("lock_failed", url.path) }
        return fd
    }

    /// Polls a non-blocking `flock` so no thread is parked while another
    /// process holds the lock. The descriptor is closed on every error,
    /// including cancellation of the waiting task.
    static func acquire(_ url: URL) async throws -> Int32 {
        let fd = try open(url)
        do {
            while flock(fd, LOCK_EX | LOCK_NB) != 0 {
                let err = errno
                if err == EINTR { continue }
                guard err == EWOULDBLOCK else {
                    throw SpikeError("lock_failed", "flock \(url.path): \(String(cString: strerror(err)))")
                }
                try await Task.sleep(for: .milliseconds(20))
            }
        } catch {
            close(fd)
            throw error
        }
        return fd
    }

    static func release(_ fd: Int32) {
        flock(fd, LOCK_UN)
        close(fd)
    }
}
