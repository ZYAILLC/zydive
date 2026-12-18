import AppCore
import CryptoKit
import Foundation
import Security
import Synchronization
import Testing

@testable import Providers

/// RSA keys for signing test ID tokens (made once, never stored).
enum TestKeys {
    nonisolated(unsafe) static let strong: SecKey = make(bits: 2048)
    nonisolated(unsafe) static let other: SecKey = make(bits: 2048)
    nonisolated(unsafe) static let weak: SecKey = make(bits: 1024)

    static func make(bits: Int) -> SecKey {
        let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: bits]
        var error: Unmanaged<CFError>?
        return SecKeyCreateRandomKey(attributes as CFDictionary, &error)!
    }

    /// The JWK (`n`, `e`) of a private key's public half.
    static func jwk(_ key: SecKey, kid: String) -> [String: Any] {
        let der = SecKeyCopyExternalRepresentation(SecKeyCopyPublicKey(key)!, nil)! as Data
        let (n, e) = parsePKCS1(der)
        return ["kty": "RSA", "kid": kid, "use": "sig", "alg": "RS256", "n": Base64URL.encode(n), "e": Base64URL.encode(e)]
    }

    /// SEQUENCE { INTEGER n, INTEGER e }.
    static func parsePKCS1(_ der: Data) -> (Data, Data) {
        var i = der.startIndex
        func readLength() -> Int {
            let first = der[i]
            i += 1
            if first < 0x80 { return Int(first) }
            var n = 0
            for _ in 0..<Int(first & 0x7F) {
                n = n << 8 | Int(der[i])
                i += 1
            }
            return n
        }
        i += 1  // SEQUENCE
        _ = readLength()
        i += 1  // INTEGER
        let nLength = readLength()
        let n = der[i..<(i + nLength)]
        i += nLength
        i += 1
        let eLength = readLength()
        let e = der[i..<(i + eLength)]
        return (Data(n), Data(e))
    }

    static func jwt(header: [String: Any], claims: [String: Any], key: SecKey) -> String {
        let h = Base64URL.encode(try! JSONSerialization.data(withJSONObject: header, options: [.sortedKeys]))
        let c = Base64URL.encode(try! JSONSerialization.data(withJSONObject: claims, options: [.sortedKeys]))
        let signed = Data("\(h).\(c)".utf8)
        let signature = SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, signed as CFData, nil)! as Data
        return "\(h).\(c).\(Base64URL.encode(signature))"
    }
}

/// A test clock for the session (`now`), moved by hand.
final class TestNow: Sendable {
    private let value: Mutex<Date>
    init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) { value = Mutex(start) }
    var date: Date { value.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { value.withLock { $0 = $0.addingTimeInterval(seconds) } }
    var function: @Sendable () -> Date { { [self] in self.date } }
}

/// A local stand-in for the sign-in server and the model API, on one port
/// of 127.0.0.1: discovery, keys, token (code and refresh grants),
/// revocation, `/v1/models` and `/v1/responses`. It checks what a real
/// server checks (the code, PKCE, the redirect address, the client id, the
/// current refresh token) and records everything it was sent.
final class MockSignInServer: Sendable {
    enum IDTokenFault: String, Sendable, CaseIterable {
        case wrongNonce, wrongAudience, wrongIssuer, expired, issuedInFuture, algorithmNone, algorithmHS256,
            unknownKid, noKid, badSignature, weakKey, noSubject, emptySession
    }

    /// What the fake browser sends back to the loopback callback.
    struct CallbackPlan: Sendable {
        var stateOverride: String?
        var error: String?
        /// nil: the right issuer; "": leave `iss` out; else this value.
        var iss: String?
        var omitClientID = false
        var clientIDOverride: String?
        var omitCode = false
        var duplicateState = false
        /// Never call back (the user closes the browser).
        var never = false
    }

    enum Earliest: Sendable {
        case seconds(Double)
        case text(String)
    }

    struct Reply: Sendable {
        var status: Int
        var body: String
        var headers: [String: String] = ["Content-Type": "application/json"]
        var delay: Double = 0
    }

    struct State {
        var issuedClientID = "oaiapp_test0001"
        var subject = "user-0001"
        var email = "person@example.test"
        var grantedScope = ChatGPTEndpoints.scopes
        var idTokenFault: IDTokenFault?
        var callback = CallbackPlan()
        var issSupported = true
        var discoveryOverride: [String: String] = [:]
        var omitRevocation = false
        var earliestRefreshAt: Earliest?
        var tokenReply: Reply?
        var refreshReplies: [Reply] = []
        var refreshDelay: Double = 0
        var revokeReplies: [Reply] = []
        var responseReplies: [LocalHTTPServer.Reply] = []
        var modelsReply: Reply?

        // Issued.
        var authorizeParams: [String: String] = [:]
        var authorizeCount = 0
        var pendingCode: String?
        var codeCount = 0
        var tokenCount = 0
        var currentRefresh: String?
        var currentAccess: String?
        var callbackPage: String?
        var callbackStatus: Int?
    }

    let server: LocalHTTPServer
    let port: UInt16
    let state: Mutex<State>
    let now: TestNow

    var issuer: String { "http://127.0.0.1:\(port)" }
    var endpoints: ChatGPTEndpoints {
        ChatGPTEndpoints(
            issuer: try! ServiceAddress(issuer), apiBase: try! ServiceAddress(issuer + "/v1"),
            resource: ChatGPTEndpoints.productionResource)
    }

    private init(server: LocalHTTPServer, port: UInt16, state: State, now: TestNow) {
        self.server = server
        self.port = port
        self.state = Mutex(state)
        self.now = now
    }

    static func start(now: TestNow = TestNow(), configure: (inout State) -> Void = { _ in }) async throws -> MockSignInServer {
        var initial = State()
        configure(&initial)
        let box = Mutex<MockSignInServer?>(nil)
        let server = try LocalHTTPServer { request in
            guard let mock = box.withLock({ $0 }) else { return .init(status: 503, parts: []) }
            return mock.handle(request)
        }
        let port = try await server.start()
        let mock = MockSignInServer(server: server, port: port, state: initial, now: now)
        box.withLock { $0 = mock }
        return mock
    }

    func stop() { server.stop() }

    func configure(_ change: (inout State) -> Void) { state.withLock { change(&$0) } }
    var snapshot: State { state.withLock { $0 } }

    /// Requests to `path` (without the query).
    func requests(_ path: String) -> [LocalHTTPServer.Request] {
        server.requests.filter { $0.path.split(separator: "?").first.map(String.init) == path }
    }

    static func form(_ body: Data) -> [String: String] {
        var out: [String: String] = [:]
        for pair in String(decoding: body, as: UTF8.self).split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? "" }
            out[kv[0]] = kv.count > 1 ? kv[1] : ""
        }
        return out
    }

    // MARK: browser

    /// Stands in for the system browser: reads the authorization address,
    /// "signs in", and calls the loopback callback the way the server would.
    var browser: @Sendable (URL) async throws -> Void {
        { [self] url in
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            var params: [String: String] = [:]
            for item in items { params[item.name] = item.value ?? "" }
            let plan = state.withLock { s -> CallbackPlan in
                s.authorizeParams = params
                s.authorizeCount += 1
                s.codeCount += 1
                s.pendingCode = "code-\(s.codeCount)"
                return s.callback
            }
            if plan.never { return }
            let code = snapshot.pendingCode!
            var query: [(String, String)] = []
            query.append(("code", code))
            query.append(("state", plan.stateOverride ?? params["state"] ?? ""))
            if plan.duplicateState { query.append(("state", "other")) }
            if plan.omitCode { query.removeFirst() }
            if let error = plan.error {
                query = [("error", error), ("state", plan.stateOverride ?? params["state"] ?? "")]
            }
            switch plan.iss {
            case nil: query.append(("iss", issuer))
            case ""?: break
            case let other?: query.append(("iss", other))
            }
            if params["client_id"] == ChatGPTEndpoints.dynamicClientID, !plan.omitClientID {
                query.append(("client_id", plan.clientIDOverride ?? snapshot.issuedClientID))
            } else if let override = plan.clientIDOverride {
                query.append(("client_id", override))
            }
            query.append(("scope", snapshot.grantedScope))
            var target = URLComponents(string: params["redirect_uri"]!)!
            target.percentEncodedQuery = FormEncoding.encode(query)
            let callback = target.url!
            Task {
                guard let (data, response) = try? await URLSession(configuration: .ephemeral).data(from: callback) else { return }
                self.state.withLock {
                    $0.callbackPage = String(decoding: data, as: UTF8.self)
                    $0.callbackStatus = (response as? HTTPURLResponse)?.statusCode
                }
            }
        }
    }

    // MARK: server

    private func json(_ status: Int, _ object: Any, delay: Double = 0) -> LocalHTTPServer.Reply {
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return reply(Reply(status: status, body: String(decoding: data, as: UTF8.self), delay: delay))
    }

    private func reply(_ r: Reply) -> LocalHTTPServer.Reply {
        var parts: [LocalHTTPServer.Part] = []
        if r.delay > 0 { parts.append(.pause(r.delay)) }
        if !r.body.isEmpty { parts.append(.bytes(Data(r.body.utf8))) }
        return LocalHTTPServer.Reply(status: r.status, headers: r.headers, parts: parts)
    }

    private func handle(_ request: LocalHTTPServer.Request) -> LocalHTTPServer.Reply {
        let path = request.path.split(separator: "?").first.map(String.init) ?? ""
        switch (request.method, path) {
        case ("GET", "/.well-known/openid-configuration"):
            let s = snapshot
            var doc: [String: Any] = [
                "issuer": issuer, "authorization_endpoint": issuer + "/api/accounts/authorize",
                "token_endpoint": issuer + "/api/accounts/oauth/token", "jwks_uri": issuer + "/.well-known/jwks.json",
                "revocation_endpoint": issuer + "/api/accounts/oauth/revoke",
                "code_challenge_methods_supported": ["S256"],
                "authorization_response_iss_parameter_supported": s.issSupported,
            ]
            if s.omitRevocation { doc["revocation_endpoint"] = nil }
            for (k, v) in s.discoveryOverride { doc[k] = v }
            return json(200, doc)
        case ("GET", "/.well-known/jwks.json"):
            return json(200, ["keys": [TestKeys.jwk(TestKeys.strong, kid: "k1"), TestKeys.jwk(TestKeys.weak, kid: "k-weak")]])
        case ("POST", "/api/accounts/oauth/token"):
            return token(Self.form(request.body))
        case ("POST", "/api/accounts/oauth/revoke"):
            let next = state.withLock { s -> Reply? in s.revokeReplies.isEmpty ? nil : s.revokeReplies.removeFirst() }
            if let next { return reply(next) }
            return LocalHTTPServer.Reply(status: 200, parts: [])
        case ("GET", "/v1/models"):
            if let r = snapshot.modelsReply { return reply(r) }
            return json(200, ["models": [
                ["slug": "gpt-a", "display_name": "GPT A", "visibility": "list"],
                ["slug": "gpt-hidden", "display_name": "Hidden", "visibility": "hide"],
                ["slug": "gpt-b", "display_name": "GPT B", "visibility": "list"],
            ]])
        case ("POST", "/v1/responses"):
            let next = state.withLock { s -> LocalHTTPServer.Reply? in
                s.responseReplies.isEmpty ? nil : s.responseReplies.removeFirst()
            }
            return next ?? .sse(Self.completedStream("click 10 20\n"))
        default:
            return LocalHTTPServer.Reply(status: 404, parts: [])
        }
    }

    static func completedStream(_ text: String) -> String {
        let delta = try! JSONSerialization.data(withJSONObject: ["type": "response.output_text.delta", "delta": text])
        return "data: \(String(decoding: delta, as: UTF8.self))\n\n"
            + "data: {\"type\":\"response.completed\",\"response\":{\"usage\":{\"input_tokens\":5,\"output_tokens\":2}}}\n\n"
    }

    private func token(_ form: [String: String]) -> LocalHTTPServer.Reply {
        switch form["grant_type"] {
        case "authorization_code":
            let s = snapshot
            state.withLock { $0.tokenCount += 1 }
            if let r = s.tokenReply { return reply(r) }
            guard form["code"] == s.pendingCode, let verifier = form["code_verifier"],
                PKCE.challenge(for: verifier) == s.authorizeParams["code_challenge"],
                form["redirect_uri"] == s.authorizeParams["redirect_uri"], form["client_id"] == s.issuedClientID,
                form["resource"] == ChatGPTEndpoints.productionResource
            else { return json(400, ["error": "invalid_grant"]) }
            state.withLock { $0.pendingCode = nil }
            return issueTokens(clientID: s.issuedClientID, nonce: s.authorizeParams["nonce"] ?? "", delay: 0)
        case "refresh_token":
            let (next, s) = state.withLock { s -> (Reply?, State) in
                s.tokenCount += 1
                return (s.refreshReplies.isEmpty ? nil : s.refreshReplies.removeFirst(), s)
            }
            if let next { return reply(next) }
            guard form["refresh_token"] == s.currentRefresh, form["client_id"] == s.issuedClientID,
                form["scope"] == nil
            else { return json(400, ["error": "refresh_token_reused"]) }
            return issueTokens(clientID: s.issuedClientID, nonce: nil, delay: s.refreshDelay)
        default:
            return json(400, ["error": "unsupported_grant_type"])
        }
    }

    private func issueTokens(clientID: String, nonce: String?, delay: Double) -> LocalHTTPServer.Reply {
        let (access, refresh, s) = state.withLock { s -> (String, String, State) in
            let n = s.tokenCount
            s.currentAccess = "access-\(n)-AbCdEfGhIjKlMnOp"
            s.currentRefresh = "refresh-\(n)-QrStUvWxYz012345"
            return (s.currentAccess!, s.currentRefresh!, s)
        }
        var body: [String: Any] = [
            "access_token": access, "refresh_token": refresh, "token_type": "Bearer", "expires_in": 3600,
            "scope": s.grantedScope,
        ]
        if let nonce { body["id_token"] = idToken(s, clientID: clientID, nonce: nonce) }
        switch s.earliestRefreshAt {
        case .seconds(let v)?: body["earliest_refresh_at"] = v
        case .text(let t)?: body["earliest_refresh_at"] = t
        case nil: break
        }
        return json(200, body, delay: delay)
    }

    func idToken(_ s: State, clientID: String, nonce: String) -> String {
        let t = now.date.timeIntervalSince1970
        var header: [String: Any] = ["alg": "RS256", "kid": "k1", "typ": "JWT"]
        var claims: [String: Any] = [
            "iss": issuer, "aud": clientID, "sub": s.subject, "email": s.email, "exp": Int(t) + 3600, "iat": Int(t),
            "nonce": nonce,
        ]
        var key = TestKeys.strong
        switch s.idTokenFault {
        case nil: break
        case .wrongNonce: claims["nonce"] = "other"
        case .wrongAudience: claims["aud"] = "oaiapp_someone_else"
        case .wrongIssuer: claims["iss"] = "https://evil.example"
        case .expired: claims["exp"] = Int(t) - 600
        case .issuedInFuture: claims["iat"] = Int(t) + 600
        case .algorithmNone: header["alg"] = "none"
        case .algorithmHS256: header["alg"] = "HS256"
        case .unknownKid: header["kid"] = "k-unknown"
        case .noKid: header["kid"] = nil
        case .badSignature: key = TestKeys.other
        case .weakKey:
            header["kid"] = "k-weak"
            key = TestKeys.weak
        case .noSubject: claims["sub"] = nil
        case .emptySession: claims["sid"] = ""
        }
        return TestKeys.jwt(header: header, claims: claims, key: key)
    }
}

/// A session against `mock`, with every consent given and an in-memory keychain.
struct SessionRig {
    let mock: MockSignInServer
    let session: ChatGPTSession
    let keychain: FakeKeychain
    let sleeper: RecordingSleeper
    let consents: ConsentStore
    let logSink: MemoryLogSink

    static func make(
        _ mock: MockSignInServer, keychain: FakeKeychain = FakeKeychain(), lockFile: URL? = nil, consent: Bool = true
    ) -> SessionRig {
        let consents = settingsConsents()
        if consent { for scope in mock.endpoints.consentScopes() { consents.grant(scope) } }
        let sleeper = RecordingSleeper()
        let sink = MemoryLogSink()
        let session = ChatGPTSession(
            endpoints: mock.endpoints, store: ChatGPTStore(service: "svc.chatgpt.test", calls: keychain),
            consents: consents, wire: URLSessionWire(), log: AppLog(sink: sink), agentName: "TestAgent",
            refreshLockFile: lockFile, now: mock.now.function, sleep: sleeper.sleep)
        return SessionRig(
            mock: mock, session: session, keychain: keychain, sleeper: sleeper, consents: consents, logSink: sink)
    }

    static let page = CallbackPage(
        successTitle: "Signed in", successBody: "Return to the app.", failureTitle: "Sign-in failed",
        failureBody: "Return to the app and try again.", language: "en")

    @discardableResult
    func login(_ target: ChatGPTLoginTarget = .automatic, timeout: Duration = .seconds(10)) async throws
        -> ChatGPTLoginOutcome
    {
        try await session.login(target, page: Self.page, timeout: timeout, openBrowser: mock.browser)
    }

    /// The error `body` throws, if any.
    static func error(_ body: () async throws -> Void) async -> (any Error)? {
        do {
            try await body()
            return nil
        } catch {
            return error
        }
    }

    static func reason(_ body: () async throws -> Void) async -> ChatGPTError.Reason? {
        (await error(body) as? ChatGPTError)?.reason
    }
}
