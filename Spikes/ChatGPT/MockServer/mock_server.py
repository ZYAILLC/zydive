#!/usr/bin/env python3
"""Local mock of the Sign in with ChatGPT (open-source token sharing) endpoints.

Python 3.9 standard library only. Listens on 127.0.0.1 and implements:
  GET  /.well-known/openid-configuration      discovery (issuer = this server)
  GET  /.well-known/jwks.json                 RS256 keys generated at start-up
  GET  /api/accounts/authorize                validates the request, then redirects
                                              straight back to the loopback callback
  POST /api/accounts/oauth/token              authorization_code (PKCE S256) and
                                              rotating refresh_token grants
  POST /api/accounts/oauth/revoke             RFC 7009 revocation, empty 200
  GET  /v1/models                             {"models": [...]} with visibility
  POST /v1/responses                          SSE stream, configurable delay/chunking
Test control (not part of the real API):
  POST /__control  JSON merged into the config (scenario, delays, layout, ...)
  GET  /__stats    counters and the non-secret parts of recorded requests

Scenarios (config "scenario"): ok, access_denied, state_mismatch, missing_client_id,
different_client_id, wrong_iss, missing_scope, bad_nonce, bad_signature, wrong_aud,
expired_id, invalid_grant_refresh, usage_limit_midstream, usage_limit_http, truncate.
"""

import argparse
import base64
import hashlib
import json
import random
import re
import secrets
import threading
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

RESOURCE = "https://api.openai.com/v1"
REQUIRED_SCOPES = {"openid", "profile", "email", "offline_access", "resource.invoke", "chatgpt.tokens.use.direct"}
FORBIDDEN_FIELDS = ["background", "conversation", "max_output_tokens", "max_tool_calls", "metadata", "moderation",
                    "multi_agent", "prompt", "prompt_cache_retention", "safety_identifier", "temperature",
                    "top_logprobs", "top_p", "truncation", "user", "previous_response_id"]
MODELS = [
    {"slug": "mock-fast", "display_name": "Mock Fast", "visibility": "list"},
    {"slug": "mock-slow", "display_name": "Mock Slow", "visibility": "list"},
    {"slug": "mock-hidden", "display_name": "Mock Hidden", "visibility": "hide"},
]

# ---------------------------------------------------------------- RSA (pure Python)

SMALL_PRIMES = [p for p in range(3, 2000) if all(p % q for q in range(2, int(p ** 0.5) + 1))]
SHA256_DIGEST_INFO = bytes.fromhex("3031300d060960864801650304020105000420")


def is_probable_prime(n, rounds=24):
    for p in SMALL_PRIMES:
        if n % p == 0:
            return n == p
    d, r = n - 1, 0
    while d % 2 == 0:
        d //= 2
        r += 1
    for _ in range(rounds):
        a = random.randrange(2, n - 2)
        x = pow(a, d, n)
        if x in (1, n - 1):
            continue
        for _ in range(r - 1):
            x = pow(x, 2, n)
            if x == n - 1:
                break
        else:
            return False
    return True


def gen_prime(bits):
    while True:
        c = secrets.randbits(bits) | (1 << (bits - 1)) | (1 << (bits - 2)) | 1
        if is_probable_prime(c):
            return c


class RSAKey:
    def __init__(self, bits=2048):
        e = 65537
        while True:
            p, q = gen_prime(bits // 2), gen_prime(bits // 2)
            phi = (p - 1) * (q - 1)
            if p != q and phi % e != 0:
                break
        self.n, self.e = p * q, e
        self.d = pow(e, -1, phi)
        self.k = (self.n.bit_length() + 7) // 8
        self.kid = b64u(hashlib.sha256(self.n.to_bytes(self.k, "big")).digest()[:12])

    def jwk(self):
        return {"kty": "RSA", "alg": "RS256", "use": "sig", "kid": self.kid,
                "n": b64u(self.n.to_bytes(self.k, "big")), "e": b64u(self.e.to_bytes(3, "big"))}

    def sign(self, msg):
        t = SHA256_DIGEST_INFO + hashlib.sha256(msg).digest()
        em = b"\x00\x01" + b"\xff" * (self.k - len(t) - 3) + b"\x00" + t
        return pow(int.from_bytes(em, "big"), self.d, self.n).to_bytes(self.k, "big")


def b64u(b):
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


def jwt(key, claims, kid=None):
    header = {"alg": "RS256", "typ": "JWT", "kid": kid or key.kid}
    signing_input = (b64u(json.dumps(header).encode()) + "." + b64u(json.dumps(claims).encode())).encode()
    return signing_input.decode() + "." + b64u(key.sign(signing_input))


# ---------------------------------------------------------------- state

class State:
    def __init__(self):
        self.lock = threading.Lock()
        self.key = RSAKey()
        self.decoy = RSAKey()  # a second published key, to exercise kid selection
        self.config = {"scenario": "ok", "first_byte_delay_ms": 150, "chunk_delay_ms": 3, "chunk_min": 1,
                       "chunk_max": 9, "crlf": False, "expires_in": 3600, "token_delay_ms": 0, "earliest_refresh_offset": 60, "layout": {}, "reject_params": []}
        self.issued_clients = set()
        self.codes = {}
        self.refresh = {}       # refresh token -> {client_id, sub, scope}
        self.used_refresh = set()
        self.access = {}        # access token -> expiry
        self.stats = {"authorize": [], "token_code": 0, "token_refresh": 0, "refresh_reused": 0,
                      "refresh_with_scope": 0, "revocations": [], "models": 0, "responses": 0,
                      "responses_bodies": [], "violations": []}


STATE = State()
ISSUER = ""


def scenario():
    return STATE.config.get("scenario", "ok")


# ---------------------------------------------------------------- handler

class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "mock-siwc/1"

    def log_message(self, fmt, *args):  # keep test output quiet
        pass

    # helpers
    def send_json(self, status, obj, headers=None):
        body = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("x-request-id", "req_mock_" + secrets.token_hex(4))
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def send_empty(self, status, headers=None):
        self.send_response(status)
        self.send_header("Content-Length", "0")
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.end_headers()

    def body(self):
        n = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(n) if n else b""

    def form(self):
        return {k: v[0] for k, v in urllib.parse.parse_qs(self.body().decode(), keep_blank_values=True).items()}

    def bearer_ok(self):
        auth = self.headers.get("Authorization", "")
        tok = auth[7:] if auth.startswith("Bearer ") else ""
        with STATE.lock:
            exp = STATE.access.get(tok)
        if exp is None or exp < time.time():
            self.send_json(401, {"error": {"code": "invalid_api_key", "message": "bad or expired token", "type": "invalid_request_error"}})
            return False
        return True

    # routing
    def do_GET(self):
        u = urllib.parse.urlsplit(self.path)
        if u.path == "/.well-known/openid-configuration":
            return self.send_json(200, {
                "issuer": ISSUER,
                "authorization_response_iss_parameter_supported": True,
                "authorization_endpoint": ISSUER + "/api/accounts/authorize",
                "token_endpoint": ISSUER + "/api/accounts/oauth/token",
                "revocation_endpoint": ISSUER + "/api/accounts/oauth/revoke",
                "jwks_uri": ISSUER + "/.well-known/jwks.json",
                "id_token_signing_alg_values_supported": ["RS256"],
                "code_challenge_methods_supported": ["S256"],
            })
        if u.path == "/.well-known/jwks.json":
            return self.send_json(200, {"keys": [STATE.decoy.jwk(), STATE.key.jwk()]})
        if u.path == "/api/accounts/authorize":
            return self.authorize(dict(urllib.parse.parse_qsl(u.query, keep_blank_values=True)))
        if u.path == "/v1/models":
            if not self.bearer_ok():
                return
            with STATE.lock:
                STATE.stats["models"] += 1
            return self.send_json(200, {"models": MODELS})
        if u.path == "/__stats":
            with STATE.lock:
                return self.send_json(200, STATE.stats)
        self.send_json(404, {"error": "not_found"})

    def do_POST(self):
        u = urllib.parse.urlsplit(self.path)
        if u.path == "/api/accounts/oauth/token":
            return self.token(self.form())
        if u.path == "/api/accounts/oauth/revoke":
            f = self.form()
            with STATE.lock:
                STATE.stats["revocations"].append({"client_id": f.get("client_id"), "token_type_hint": f.get("token_type_hint"),
                                                   "known_token": f.get("token") in STATE.refresh})
                STATE.refresh.pop(f.get("token"), None)
            return self.send_empty(200)
        if u.path == "/v1/responses":
            return self.handle_responses()
        if u.path == "/__control":
            cfg = json.loads(self.body() or b"{}")
            with STATE.lock:
                STATE.config.update(cfg)
            return self.send_json(200, STATE.config)
        self.send_json(404, {"error": "not_found"})

    # authorize
    def authorize(self, q):
        problems = []
        cid = q.get("client_id", "")
        dynamic = cid == "dynamic_agent_client"
        with STATE.lock:
            known = cid in STATE.issued_clients
        if not dynamic and not known:
            problems.append("unknown client_id")
        if dynamic and not q.get("agent_name_hint"):
            problems.append("agent_name_hint required for registration")
        if not dynamic and "agent_name_hint" in q:
            problems.append("agent_name_hint must be omitted on reauthorization")
        if q.get("response_type") != "code":
            problems.append("response_type")
        if not re.fullmatch(r"http://127\.0\.0\.1:\d+/auth/callback", q.get("redirect_uri", "")):
            problems.append("redirect_uri must be http://127.0.0.1:<port>/auth/callback")
        if q.get("code_challenge_method") != "S256" or len(q.get("code_challenge", "")) != 43:
            problems.append("PKCE S256 required")
        if set(q.get("scope", "").split()) != REQUIRED_SCOPES:
            problems.append("scope")
        if q.get("resource") != RESOURCE:
            problems.append("resource")
        if not re.fullmatch(r"urn:uuid:[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}", q.get("ext_agent_host_id", "")):
            problems.append("ext_agent_host_id must be a urn:uuid v4")
        if not q.get("state") or not q.get("nonce"):
            problems.append("state and nonce required")
        with STATE.lock:
            STATE.stats["authorize"].append({
                "client_id": cid, "agent_name_hint": q.get("agent_name_hint"),
                "ext_agent_host_id": q.get("ext_agent_host_id"), "has_id_token_hint": "id_token_hint" in q,
                "login_hint": "login_hint" in q, "problems": problems})
        if problems:
            body = ("invalid authorization request: " + "; ".join(problems)).encode()
            self.send_response(400)
            self.send_header("Content-Type", "text/plain")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return

        sc = scenario()
        redirect = q["redirect_uri"]
        params = {"state": q["state"]}
        if sc == "access_denied":
            params["error"] = "access_denied"
            params["error_description"] = "The user declined"
        else:
            issued = "oaiapp_mock_" + secrets.token_hex(6) if dynamic else cid
            if sc == "different_client_id":
                issued = "oaiapp_mock_other"
            granted = REQUIRED_SCOPES - ({"chatgpt.tokens.use.direct"} if sc == "missing_scope" else set())
            code = "mock_code_" + secrets.token_urlsafe(16)
            with STATE.lock:
                STATE.issued_clients.add(issued)
                STATE.codes[code] = {"client_id": issued, "challenge": q["code_challenge"], "redirect_uri": redirect,
                                     "nonce": q["nonce"], "scope": " ".join(sorted(granted)), "scenario": sc}
            params.update({"code": code, "scope": " ".join(sorted(granted)), "iss": ISSUER})
            if sc != "missing_client_id":
                params["client_id"] = issued
            if sc == "state_mismatch":
                params["state"] = "tampered-" + secrets.token_hex(4)
            if sc == "wrong_iss":
                params["iss"] = "https://evil.example"
        self.send_empty(302, {"Location": redirect + "?" + urllib.parse.urlencode(params)})

    # token
    def token(self, f):
        grant = f.get("grant_type")
        if f.get("resource") != RESOURCE:
            return self.send_json(400, {"error": "invalid_target", "error_description": "resource"})
        if grant == "authorization_code":
            with STATE.lock:
                rec = STATE.codes.pop(f.get("code", ""), None)
                STATE.stats["token_code"] += 1
            if rec is None:
                return self.send_json(400, {"error": "invalid_grant", "error_description": "unknown or used code"})
            verifier_hash = b64u(hashlib.sha256(f.get("code_verifier", "").encode()).digest())
            if (f.get("client_id") != rec["client_id"] or f.get("redirect_uri") != rec["redirect_uri"]
                    or verifier_hash != rec["challenge"]):
                return self.send_json(400, {"error": "invalid_grant", "error_description": "client_id, redirect_uri or PKCE mismatch"})
            return self.issue(rec["client_id"], "user_mock_1", rec["scope"], rec["nonce"], rec["scenario"])
        if grant == "refresh_token":
            rt = f.get("refresh_token", "")
            time.sleep(STATE.config.get("token_delay_ms", 0) / 1000.0)
            with STATE.lock:
                STATE.stats["token_refresh"] += 1
                if "scope" in f:
                    STATE.stats["refresh_with_scope"] += 1
                if rt in STATE.used_refresh:
                    STATE.stats["refresh_reused"] += 1
                    reused = True
                else:
                    reused = False
                rec = STATE.refresh.get(rt)
            if scenario() == "invalid_grant_refresh":
                return self.send_json(400, {"error": "invalid_grant", "error_description": "refresh token revoked"})
            if reused:
                return self.send_json(400, {"error": "refresh_token_reused"})
            if rec is None or rec["client_id"] != f.get("client_id"):
                return self.send_json(400, {"error": "invalid_grant"})
            with STATE.lock:
                STATE.refresh.pop(rt, None)
                STATE.used_refresh.add(rt)
            return self.issue(rec["client_id"], rec["sub"], rec["scope"], None, "ok")
        return self.send_json(400, {"error": "unsupported_grant_type"})

    def issue(self, client_id, sub, scope, nonce, sc):
        now = int(time.time())
        expires_in = int(STATE.config.get("expires_in", 3600))
        at, rt = "mock_at_" + secrets.token_urlsafe(24), "mock_rt_" + secrets.token_urlsafe(24)
        with STATE.lock:
            STATE.access[at] = now + expires_in
            STATE.refresh[rt] = {"client_id": client_id, "sub": sub, "scope": scope}
        body = {"access_token": at, "refresh_token": rt, "token_type": "Bearer", "expires_in": expires_in,
                "scope": scope, "earliest_refresh_at": now + int(STATE.config.get("earliest_refresh_offset", 60))}
        if nonce is not None:
            claims = {"iss": ISSUER, "sub": sub, "aud": client_id, "iat": now, "exp": now + 3600,
                      "nonce": nonce, "email": "tester@example.invalid", "email_verified": True}
            if sc == "bad_nonce":
                claims["nonce"] = "other-nonce"
            if sc == "wrong_aud":
                claims["aud"] = "oaiapp_someone_else"
            if sc == "expired_id":
                claims["exp"] = now - 3600
            tok = jwt(STATE.key, claims)
            if sc == "bad_signature":
                head, payload, sig = tok.split(".")
                tok = head + "." + b64u(json.dumps(dict(claims, sub="attacker")).encode()) + "." + sig
            body["id_token"] = tok
        return self.send_json(200, body)

    # responses
    def handle_responses(self):
        if not self.bearer_ok():
            return
        try:
            req = json.loads(self.body())
        except ValueError:
            return self.send_json(400, {"error": {"code": "invalid_json", "message": "bad JSON"}})
        problems = []
        if req.get("store") is not False:
            problems.append(("store", "store must be false"))
        if req.get("stream") is not True:
            problems.append(("stream", "stream must be true"))
        for f in FORBIDDEN_FIELDS:
            if f in req:
                problems.append((f, f + " is not supported"))
        image_parts = []
        for i, item in enumerate(req.get("input") or []):
            if item.get("role") == "system":
                problems.append(("input[%d].role" % i, "system messages are rejected; use instructions"))
            content = item.get("content")
            if isinstance(content, list):
                for j, part in enumerate(content):
                    if part.get("type") == "input_image":
                        image_parts.append(part)
                        if "detail" in part and "detail" in STATE.config.get("reject_params", []):
                            problems.append(("input[%d].content[%d].detail" % (i, j), "detail is not supported"))
        if "reasoning.effort" in STATE.config.get("reject_params", []) and "effort" in (req.get("reasoning") or {}):
            problems.append(("reasoning.effort", "reasoning.effort is not supported"))
        if "service_tier" in req and "service_tier" in STATE.config.get("reject_params", []):
            problems.append(("service_tier", "service tier override is not supported"))
        if req.get("model") not in [m["slug"] for m in MODELS]:
            problems.append(("model", "model not available"))
        with STATE.lock:
            STATE.stats["responses"] += 1
            STATE.stats["responses_bodies"].append({
                "model": req.get("model"), "store": req.get("store"), "stream": req.get("stream"),
                "has_instructions": bool(req.get("instructions")), "images": len(image_parts),
                "image_detail": [p.get("detail") for p in image_parts], "reasoning": req.get("reasoning"),
                "keys": sorted(req.keys())})
        if problems:
            field, msg = problems[0]
            return self.send_json(400, {"error": {"code": "subscription_sharing_unsupported_capability", "param": field,
                                                  "message": msg, "type": "invalid_request_error"}})
        if scenario() == "usage_limit_http":
            return self.send_json(429, {"error": {"code": "subscription_sharing_usage_limit_exceeded",
                                                  "message": "usage limit", "type": "usage_limit"}})
        self.stream(req)

    def reply_for(self, req):
        text = ""
        for item in req.get("input") or []:
            for part in item.get("content") if isinstance(item.get("content"), list) else []:
                if part.get("type") == "input_text":
                    text += part.get("text", "")
        m = re.search(r'click the "([^"]+)" button', text)
        layout = STATE.config.get("layout") or {}
        if m and m.group(1) in layout:
            x, y = layout[m.group(1)]
        else:
            x, y = 640, 400
        n = STATE.stats["responses"]
        # Chinese prose first (exercises split UTF-8), command with or without a trailing newline.
        return "好的，点击“%s”。\nclick %d %d%s" % (m.group(1) if m else "?", x, y, "\n" if n % 2 else "")

    def stream(self, req):
        cfg = dict(STATE.config)
        sc = cfg.get("scenario", "ok")
        nl = "\r\n" if cfg.get("crlf") else "\n"
        rid = "resp_mock_" + secrets.token_hex(6)
        events = []

        def ev(obj, pretty=False):
            data = json.dumps(obj, ensure_ascii=False, indent=1 if pretty else None)
            lines = ["event: " + obj["type"]] + ["data: " + l for l in data.split("\n")]
            events.append(nl.join(lines) + nl + nl)

        resp = {"id": rid, "object": "response", "status": "in_progress", "model": req.get("model"), "store": False}
        ev({"type": "response.created", "response": resp}, pretty=True)  # multi-line data:
        events.append(": keep-alive" + nl + nl)
        ev({"type": "response.in_progress", "response": resp})
        ev({"type": "response.output_item.added", "output_index": 0, "item": {"type": "message", "role": "assistant", "content": []}})
        ev({"type": "response.content_part.added", "output_index": 0, "content_index": 0, "part": {"type": "output_text", "text": ""}})
        reply = self.reply_for(req)
        pieces, i = [], 0
        while i < len(reply):
            k = random.randint(1, 4)
            pieces.append(reply[i:i + k])
            i += k
        for idx, p in enumerate(pieces):
            ev({"type": "response.output_text.delta", "output_index": 0, "content_index": 0, "delta": p})
            if sc == "usage_limit_midstream" and idx == 2:
                ev({"type": "response.failed", "response": dict(resp, status="failed", error={
                    "code": "subscription_sharing_usage_limit_exceeded", "message": "usage limit reached"})})
                break
        else:
            if sc != "truncate":
                ev({"type": "response.output_text.done", "output_index": 0, "content_index": 0, "text": reply})
                ev({"type": "response.completed", "response": dict(resp, status="completed")})

        raw = "".join(events).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Transfer-Encoding", "chunked")
        self.send_header("x-request-id", "req_mock_" + secrets.token_hex(4))
        self.end_headers()
        self.wfile.flush()
        time.sleep(cfg.get("first_byte_delay_ms", 0) / 1000.0)
        pos = 0
        while pos < len(raw):
            k = random.randint(int(cfg.get("chunk_min", 1)), int(cfg.get("chunk_max", 9)))
            chunk = raw[pos:pos + k]
            pos += k
            self.wfile.write(b"%x\r\n%s\r\n" % (len(chunk), chunk))
            self.wfile.flush()
            time.sleep(cfg.get("chunk_delay_ms", 0) / 1000.0)
        self.wfile.write(b"0\r\n\r\n")
        self.wfile.flush()


def main():
    global ISSUER
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=0)
    ap.add_argument("--port-file")
    args = ap.parse_args()
    srv = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
    srv.daemon_threads = True
    ISSUER = "http://127.0.0.1:%d" % srv.server_address[1]
    if args.port_file:
        with open(args.port_file + ".tmp", "w") as f:
            f.write(str(srv.server_address[1]))
        import os
        os.replace(args.port_file + ".tmp", args.port_file)
    print("mock server on " + ISSUER, flush=True)
    srv.serve_forever()


if __name__ == "__main__":
    main()
