import ChatGPTSpikeCore
import Foundation

let usage = """
usage: chatgpt-spike <command> [options]

commands:
  login                      Sign in with ChatGPT in the browser (first time: dynamic registration)
  status                     Show the stored registration (never prints tokens)
  refresh [--force [--ignore-earliest]] [--concurrent N]
  logout                     Revoke the session, clear tokens, keep client_id and host id
  models                     List models with visibility == "list"
  bench --model SLUG [--runs 10] [--effort low] [--detail low] [--width 1280]
  probe-params --model SLUG  Check whether reasoning.effort, image detail, service_tier are accepted
  probe-authorize            Unauthenticated GET of the authorize URL (no login), prints status + redirect
  layout [--out FILE.jpg]    Write the synthetic test window and print its buttons
  reset                      Delete every Keychain item of the selected service (host id included)

options:
  --issuer URL               default https://auth.openai.com
  --api-base URL             default https://api.openai.com/v1
  --keychain-service NAME    default ai.zydive.dev.spike.chatgpt
  --results-dir DIR          default ~/Library/Application Support/zydive-dev/spikes
  --open-with EXECUTABLE     open the authorize URL with this program instead of the browser
  --timeout SECONDS          login callback timeout, default 300
  --agent-name NAME          agent_name_hint, default ZyDive
  --lang en|zh               output language, default en
"""

struct Options {
    var command = ""
    var flags: [String: String] = [:]
    var switches: Set<String> = []

    init(_ args: [String]) {
        var i = 0
        let switchNames: Set<String> = ["--force", "--stop-at-command", "--ignore-earliest", "--only-dynamic", "--save"]
        while i < args.count {
            let a = args[i]
            if a.hasPrefix("--") {
                if switchNames.contains(a) { switches.insert(a) } else if i + 1 < args.count { flags[a] = args[i + 1]; i += 1 }
            } else if command.isEmpty {
                command = a
            }
            i += 1
        }
    }

    func url(_ k: String, _ def: String) throws -> URL {
        guard let u = URL(string: flags[k] ?? def), Endpoints.allowed(u) else {
            throw SpikeError("bad_option", "\(k) must be https, or http on 127.0.0.1")
        }
        return u
    }

    func int(_ k: String, _ def: Int) -> Int { flags[k].flatMap(Int.init) ?? def }
}

func out(_ s: String) { print(s) }
func fmt(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "-" }

let opts = Options(Array(CommandLine.arguments.dropFirst()))
L10n.lang = (opts.flags["--lang"] ?? ProcessInfo.processInfo.environment["ZYDIVE_LANG"]) == "zh" ? .zh : .en

func makeClient() throws -> (AuthClient, Endpoints, URL) {
    let endpoints = Endpoints(issuer: try opts.url("--issuer", "https://auth.openai.com"),
                              apiBase: try opts.url("--api-base", "https://api.openai.com/v1"))
    let service = opts.flags["--keychain-service"] ?? "ai.zydive.dev.spike.chatgpt"
    let resultsDir = opts.flags["--results-dir"].map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/zydive-dev/spikes")
    let lock = resultsDir.appendingPathComponent("locks/\(service).lock")
    return (AuthClient(endpoints: endpoints, keychain: Keychain(service: service), lockFile: lock), endpoints, resultsDir)
}

func openBrowser(_ url: URL) async throws {
    let p = Process()
    if let exe = opts.flags["--open-with"] {
        p.executableURL = URL(fileURLWithPath: exe)
    } else {
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    }
    p.arguments = [url.absoluteString]
    p.standardOutput = FileHandle.nullDevice
    try p.run() // do not wait: the callback arrives while it runs
}

/// GET without following redirects, without cookies.
final class NoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }

    static func get(_ url: URL) async throws -> (Int, String?) {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCache = nil
        let session = URLSession(configuration: c, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var req = URLRequest(url: url)
        req.setValue("text/html", forHTTPHeaderField: "Accept")
        let (_, resp) = try await session.data(for: req)
        let h = resp as? HTTPURLResponse
        return (h?.statusCode ?? 0, h?.value(forHTTPHeaderField: "Location"))
    }
}

func run() async throws -> Int32 {
    switch opts.command {
    case "login":
        let (client, _, _) = try makeClient()
        out(L10n.t("login.continue"))
        let timeout = opts.int("--timeout", 300)
        out(L10n.t("login.waiting", timeout))
        let r = try await client.login(agentName: opts.flags["--agent-name"] ?? "ZyDive", timeout: TimeInterval(timeout)) { url in
            try await openBrowser(url)
        }
        out(L10n.t("login.success"))
        if r.newRegistration { out(L10n.t("login.notice")) }
        out("client_id=\(r.record.client_id) scopes=\(r.record.scopes.joined(separator: " "))")
        return 0

    case "status":
        let (client, _, _) = try makeClient()
        guard let r = try client.keychain.loadRecord() else {
            out("registration=none host_id=\(try client.keychain.read(Keychain.hostAccount) != nil ? "present" : "none")")
            return 0
        }
        let expires = r.expiresAt.map { ISO8601DateFormatter().string(from: $0) } ?? "-"
        let earliest = r.earliest_refresh_at.map { ISO8601DateFormatter().string(from: $0) } ?? "-"
        out("registration=present client_id=\(r.client_id) host_id=\(r.ext_agent_host_id) subject=\(r.subject ?? "-") tokens=\(r.hasTokens ? "present" : "none") plan_usage=\(r.plan_usage_enabled) expires_at=\(expires) earliest_refresh_at=\(earliest) scopes=\(r.scopes.joined(separator: ","))")
        return 0

    case "refresh":
        let (client, _, _) = try makeClient()
        let n = max(1, opts.int("--concurrent", 1))
        let force = opts.switches.contains("--force")
        let ignore = opts.switches.contains("--ignore-earliest")
        let outcomes = try await withThrowingTaskGroup(of: RefreshOutcome.self) { g in
            for _ in 0..<n { g.addTask { try await client.refresh(force: force, ignoreEarliest: ignore).1 } }
            var all: [RefreshOutcome] = []
            for try await o in g { all.append(o) }
            return all
        }
        let calls = await client.refreshNetworkCalls
        if outcomes.contains(where: { if case .byOtherProcess = $0 { return true } else { return false } }) {
            out(L10n.t("refresh.skipped"))
        } else {
            out(L10n.t("refresh.done"))
        }
        out("callers=\(n) network_refreshes=\(calls)")
        return 0

    case "logout":
        let (client, _, _) = try makeClient()
        switch try await client.logout() {
        case nil: out(L10n.t("logout.none"))
        case true?: out(L10n.t("logout.revoked"))
        case false?: out(L10n.t("logout.unconfirmed"))
        }
        return 0

    case "models":
        let (client, endpoints, _) = try makeClient()
        let token = try await client.validAccessToken()
        let models = try await ModelsAPI.list(apiBase: endpoints.apiBase, token: token)
        out(L10n.t("models.header"))
        for m in models { out("  \(m.slug) — \(m.display_name ?? m.slug)") }
        return 0

    case "layout":
        let w = TestWindow.render(width: opts.int("--width", 1280), height: opts.int("--width", 1280) * 800 / 1280)
        if let path = opts.flags["--out"] { try w.jpeg.write(to: URL(fileURLWithPath: path)) }
        for b in w.buttons { out("\(b.label) x=\(b.x) y=\(b.y) w=\(b.w) h=\(b.h) center=\(b.centerX),\(b.centerY)") }
        out("jpeg_bytes=\(w.jpeg.count) size=\(w.width)x\(w.height)")
        return 0

    case "bench":
        guard let model = opts.flags["--model"] else { throw SpikeError("bad_option", "--model is required") }
        let (client, endpoints, resultsDir) = try makeClient()
        let runs = max(1, opts.int("--runs", 10))
        let width = opts.int("--width", 1280)
        let renderStart = Date()
        let window = TestWindow.render(width: width, height: width * 800 / 1280)
        let renderSeconds = Date().timeIntervalSince(renderStart)
        // Warm-up: validates the token and model and opens the connection.
        let token = try await client.validAccessToken()
        let models = try await ModelsAPI.list(apiBase: endpoints.apiBase, token: token)
        if !models.contains(where: { $0.slug == model }) {
            FileHandle.standardError.write(Data("warning: \(model) is not in the visible model list\n".utf8))
        }
        var results: [BenchRun] = []
        for i in 0..<runs {
            let token = try await client.validAccessToken()
            let target = window.buttons[i % window.buttons.count]
            var req = ResponsesRequest(model: model, instructions: Prompts.benchInstructions,
                                       userText: Prompts.benchTask(target.label, window.width, window.height))
            req.imageDataURL = window.dataURL
            req.imageDetail = opts.flags["--detail"]
            req.reasoningEffort = opts.flags["--effort"]
            let t = await ResponsesStream.run(apiBase: endpoints.apiBase, token: token, request: req,
                                              imageSize: (window.width, window.height),
                                              stopAtCommand: opts.switches.contains("--stop-at-command"))
            let hit = t.command.flatMap { c in c.x.flatMap { x in c.y.map { target.contains(x, $0) } } }
            results.append(BenchRun(run: i + 1, target: target.label, timing: t, hit: hit))
            let outcome = t.error.map { "error \($0)" + (t.errorParam.map { " param=\($0)" } ?? "") }
                ?? (t.command?.raw ?? "no command: \(t.text.prefix(80))") + (hit == true ? " (hit)" : hit == false ? " (miss)" : "")
            out(L10n.t("bench.run", i + 1, runs, target.label, fmt(t.firstCommand), fmt(t.headers), fmt(t.firstDelta), outcome))
            if t.error == "subscription_sharing_usage_limit_exceeded" { out(L10n.t("usage.limit")); break }
            if let e = t.error, e.hasPrefix("subscription_sharing_unsupported_capability") || e == "subscription_sharing_user_not_eligible" { break }
        }
        let ok = results.filter { $0.timing.error == nil && $0.timing.firstCommand != nil }
        let firsts = ok.compactMap { $0.timing.firstCommand }
        let report = BenchReport(
            date: Date(), apiBase: endpoints.apiBase.absoluteString, model: model,
            effort: opts.flags["--effort"], detail: opts.flags["--detail"], imageBytes: window.jpeg.count,
            imageSize: "\(window.width)x\(window.height)", runs: results, okRuns: ok.count,
            hits: results.filter { $0.hit == true }.count,
            medianFirstCommand: median(firsts), maxFirstCommand: firsts.max(),
            medianFirstByte: median(ok.compactMap { $0.timing.firstByte }),
            medianFirstDelta: median(ok.compactMap { $0.timing.firstDelta }),
            medianCompleted: median(ok.compactMap { $0.timing.completed }),
            errors: results.compactMap { $0.timing.error }, renderAndEncodeSeconds: renderSeconds)
        out(L10n.t("bench.summary", model, fmt(report.medianFirstCommand), fmt(report.maxFirstCommand), ok.count, report.hits))
        out(L10n.t("results.written", try ResultsWriter.write(report, dir: resultsDir, name: "bench").path))
        return report.errors.isEmpty ? 0 : 4

    case "probe-params":
        guard let model = opts.flags["--model"] else { throw SpikeError("bad_option", "--model is required") }
        let (client, endpoints, resultsDir) = try makeClient()
        let small = TestWindow.render(width: 320, height: 200)
        var results: [ProbeResult] = []
        for (name, req) in ParamProbe.variants(model: model, image: small) {
            let token = try await client.validAccessToken()
            let t = await ResponsesStream.run(apiBase: endpoints.apiBase, token: token, request: req, imageSize: (320, 200))
            let accepted = t.error == nil && t.completed != nil
            results.append(ProbeResult(variant: name, accepted: accepted, error: t.error, param: t.errorParam,
                                       httpStatus: t.httpStatus, seconds: t.completed ?? t.headers))
            out("\(name): \(accepted ? "accepted" : "rejected") \(t.error ?? "")\(t.errorParam.map { " param=\($0)" } ?? "") http=\(t.httpStatus.map(String.init) ?? "-")")
            if t.error == "subscription_sharing_usage_limit_exceeded" { out(L10n.t("usage.limit")); break }
        }
        let report = ProbeReport(date: Date(), apiBase: endpoints.apiBase.absoluteString, model: model, results: results)
        out(L10n.t("results.written", try ResultsWriter.write(report, dir: resultsDir, name: "probe-params").path))
        return 0

    case "probe-authorize":
        // Unauthenticated: GET the authorize URL once, do not follow the redirect,
        // report status and redirect host+path only (no cookies, no body).
        let endpoints = Endpoints(issuer: try opts.url("--issuer", "https://auth.openai.com"))
        let issuer = endpoints.issuer.absoluteString.hasSuffix("/") ? String(endpoints.issuer.absoluteString.dropLast()) : endpoints.issuer.absoluteString
        var cases: [(String, String, String?, String)] = [
            ("dynamic_agent_client", "dynamic_agent_client", "ZyDive", "http://127.0.0.1:1455/auth/callback"),
            ("unknown client_id (control)", "oaiapp_unknown_zydive_probe", nil, "http://127.0.0.1:1455/auth/callback"),
            ("non-loopback redirect (control)", "dynamic_agent_client", "ZyDive", "https://example.com/auth/callback"),
        ]
        if opts.switches.contains("--only-dynamic") { cases = Array(cases.prefix(1)) }
        var rows: [[String: String]] = []
        for (label, cid, name, redirect) in cases {
            let url = AuthClient.authorizeURL(
                endpoint: URL(string: issuer + "/api/accounts/authorize")!, clientID: cid, agentName: name,
                hostID: "urn:uuid:" + UUID().uuidString.lowercased(), redirectURI: redirect,
                state: RandomValue.token(), nonce: RandomValue.token(), challenge: PKCE().challenge)
            let (status, location) = try await NoRedirect.get(url)
            let loc = location.flatMap { URLComponents(string: $0) }.map { "\($0.host ?? "")\($0.path)" } ?? "-"
            out("\(label): HTTP \(status) -> \(loc)")
            rows.append(["case": label, "status": String(status), "location": loc])
        }
        if opts.switches.contains("--save") {
            let (_, _, dir) = try makeClient()
            out(L10n.t("results.written", try ResultsWriter.write(rows, dir: dir, name: "probe-authorize").path))
        }
        return 0

    case "reset":
        let (client, _, _) = try makeClient()
        try client.keychain.reset()
        out("deleted keychain items for service \(client.keychain.service)")
        return 0

    default:
        out(usage)
        return opts.command.isEmpty || opts.command == "help" ? 0 : 2
    }
}

do {
    exit(try await run())
} catch let e as SpikeError {
    FileHandle.standardError.write(Data("\(L10n.t("error.prefix")): \(e)\n".utf8))
    let authCodes: Set<String> = ["not_signed_in", "plan_usage_not_enabled", "invalid_grant", "invalid_refresh_token",
                                  "token_expired", "refresh_token_expired", "refresh_token_invalidated", "refresh_token_reused"]
    exit(authCodes.contains(e.code) ? 3 : 1)
} catch {
    FileHandle.standardError.write(Data("\(L10n.t("error.prefix")): \(Redact.text(String(describing: error)))\n".utf8))
    exit(1)
}
