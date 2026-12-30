"""Fixed read-only tool set, PKCE consent and a single writer for rotating credentials."""

from __future__ import annotations

import base64
import fcntl
import hashlib
import json
import os
import re
import secrets
import ssl
import subprocess
import time
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from urllib import error, parse, request
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

RESOURCE = "/mcp"
TOOLS = frozenset(
    "list_days read_records read_transcript play_audio read_memory list_todos list_sound_clips search".split()
)
ROOT = Path.home() / "Library/Application Support/PersonOS"
STATE = ROOT / "SayverSync"
VAULT = Path(__file__).with_name("vault-mcp")
MAX_BODY = 16 * 1024 * 1024


class Failure(Exception):
    """Only constant messages and tool names can reach the scheduler."""


class Reauthorize(Failure):
    pass


def source_zone(value) -> ZoneInfo:
    """Only the upstream calendar defines the dates accepted by the MCP tools."""
    if not isinstance(value, str) or not value or len(value) > 255:
        raise Failure("invalid-timezone")
    try:
        return ZoneInfo(value)
    except (ValueError, OSError, ZoneInfoNotFoundError):
        raise Failure("invalid-timezone") from None


def atomic(path: Path, data: object) -> None:
    tmp = path.with_name("." + secrets.token_hex(16))
    try:
        with tmp.open("xb") as f:
            f.write(json.dumps(data, ensure_ascii=False, separators=(",", ":")).encode())
            f.flush()
            os.fsync(f.fileno())
        tmp.replace(path)
    finally:
        tmp.unlink(missing_ok=True)


@contextmanager
def exclusive(name: str):
    STATE.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (STATE / name).open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        yield


def vault(operation: str, data=None):
    result = subprocess.run(
        [VAULT, operation],
        timeout=12,
        check=False,
        capture_output=True,
        input=json.dumps(data).encode() if data else b"",
    )
    if result.returncode == 2:
        raise Reauthorize("login-required")
    if result.returncode:
        raise Failure("keychain-unavailable")
    return json.loads(result.stdout) if result.stdout else None


class NoRedirect(request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


HTTP = request.build_opener(
    request.ProxyHandler({}), NoRedirect(), request.HTTPSHandler(context=ssl.create_default_context())
)


def send(url: str, data: dict | None, *, form=False, headers=None, method=None):
    raw = None if data is None else parse.urlencode(data).encode() if form else json.dumps(data).encode()
    mime = "application/x-www-form-urlencoded" if form else "application/json"
    req = request.Request(url, data=raw, method=method, headers={"Content-Type": mime, **(headers or {})})
    with HTTP.open(req, timeout=35) as r:
        raw = r.read(MAX_BODY + 1)
        if len(raw) > MAX_BODY:
            raise Failure("response-too-large")
        if r.status == 202 or not raw:
            return {}
        if r.headers.get_content_type() == "text/event-stream":
            lines = [x[5:].strip() for x in raw.splitlines() if x.startswith(b"data:") and x[5:].strip()]
            if not lines:
                raise Failure("empty-event-stream")
            raw = lines[-1]
        return json.loads(raw)


def check_origin(host: str) -> str:
    if not re.fullmatch(r"[a-z0-9-]+(?:\.[a-z0-9-]+)+", host):
        raise Failure("invalid-host")
    return "https://" + host


def exchange(grant, *, persist=True, **args):
    origin = check_origin(grant["host"])
    if grant.get("resource") != origin + RESOURCE or not grant.get("scopes"):
        raise Reauthorize("login-required")
    try:
        result = send(
            origin + "/token",
            dict(resource=origin + RESOURCE, client_id=grant["client_id"], **args),
            form=True,
        )
    except error.HTTPError as exc:
        if exc.code in (400, 401, 403):
            raise Reauthorize("grant-expired") from None
        raise
    requested = set(grant["scopes"])
    raw = result.get("scope", " ".join(grant["scopes"]))
    approved = set(raw.split()) if isinstance(raw, str) else set()
    if not approved or not approved <= requested:
        raise Reauthorize("scope-mismatch")
    if args["grant_type"] == "refresh_token" and approved != requested:
        raise Reauthorize("scope-mismatch")
    if not result.get("refresh_token") or not result.get("access_token"):
        raise Reauthorize("missing-token")
    grant.update(
        scopes=sorted(approved),
        access=result["access_token"],
        refresh=result["refresh_token"],
        until=time.time() + int(result["expires_in"]) - 90,
    )
    if persist:
        vault("store", grant)


REGISTRATION_FIELDS = (
    "client_id",
    "client_name",
    "redirect_uris",
    "grant_types",
    "response_types",
    "token_endpoint_auth_method",
    "scope",
)


def management(origin, client_id, registration):
    """Never forward the registration bearer to a redirect or to a resource endpoint."""
    uri = registration.get("registration_client_uri")
    token = registration.get("registration_access_token")
    if (
        not isinstance(client_id, str)
        or not re.fullmatch(r"[a-zA-Z0-9_-]{1,256}", client_id)
        or registration.get("client_id") != client_id
        or uri != origin + "/register/" + client_id
        or not isinstance(token, str)
        or not token.strip()
        or any(ch.isspace() for ch in token)
        or not all(key in registration for key in REGISTRATION_FIELDS)
    ):
        raise Reauthorize("registration-unavailable")
    return uri, token


def register(origin, redirect, scope):
    body = dict(
        client_name="PersonOS · Sayver 持续同步",
        redirect_uris=[redirect],
        token_endpoint_auth_method="none",
        grant_types=["authorization_code", "refresh_token"],
        response_types=["code"],
        scope=scope,
    )
    result = send(origin + "/register", body)
    if set(result.get("scope", "").split()) != set(scope.split()):
        raise Failure("registration-scope")
    client_id = result["client_id"]
    if "registration_client_uri" not in result and "registration_access_token" not in result:
        return client_id, None
    uri, token = management(origin, client_id, result)
    if any(
        result[k] != body[k]
        for k in ("redirect_uris", "grant_types", "response_types", "token_endpoint_auth_method")
    ):
        raise Failure("registration-mismatch")
    # The issuer supplies the registered display name, which can differ from the proposed name.
    fields = {k: result[k] for k in REGISTRATION_FIELDS}
    return client_id, dict(fields, registration_client_uri=uri, registration_access_token=token)


def update_scope(uri, headers, fields):
    try:
        return send(uri, fields, method="PUT", headers=headers)
    except error.HTTPError as exc:
        if exc.code != 409 and exc.code < 500:
            raise
    except (error.URLError, ConnectionError, TimeoutError, json.JSONDecodeError):
        pass
    # A lost response can follow a successful update. Confirm the result before consent.
    return send(uri, None, headers=headers)


def renew_registration(origin, previous, scope, on_revoked=None):
    if previous.get("resource") != origin + RESOURCE:
        raise Reauthorize("registration-unavailable")
    client_id = previous["client_id"]
    registration = previous.get("registration")
    # A phone may approve only part of a registration. Renewal must preserve that choice.
    if set(scope.split()) <= set(previous.get("scopes", ())):
        return client_id, registration
    uri, token = management(origin, client_id, registration or {})
    headers = {"Authorization": "Bearer " + token}
    fields = {k: registration[k] for k in REGISTRATION_FIELDS}
    fields["scope"] = scope
    try:
        current = send(uri, None, headers=headers)
        management(origin, client_id, current)
        if any(current.get(k) != v for k, v in fields.items() if k != "scope"):
            raise Failure("registration-mismatch")
        if set(scope.split()) <= set(current["scope"].split()):
            if set(registration["scope"].split()) == set(current["scope"].split()):
                return client_id, registration
            reply = current
        else:
            reply = update_scope(uri, headers, fields)
    except error.HTTPError as exc:
        if exc.code in (401, 403, 404, 410):
            raise Reauthorize("registration-unavailable") from None
        raise
    if any(reply.get(k) != v for k, v in fields.items()):
        raise Failure("registration-mismatch")
    uri, token = management(origin, client_id, reply)
    updated = dict(fields, registration_client_uri=uri, registration_access_token=token)
    # Updating a registration revokes its read grants, even when consent is cancelled.
    # Keep only registration management until a new subject and grant are verified.
    vault(
        "store",
        dict(
            host=previous["host"],
            resource=origin + RESOURCE,
            client_id=client_id,
            registration=updated,
            scopes=[],
        ),
    )
    if on_revoked:
        on_revoked()
    return client_id, updated


def resource_metadata(origin, scope):
    """Use the server challenge and constrain discovery to the configured Sayver origin."""
    endpoint = origin + "/.well-known/oauth-protected-resource" + RESOURCE
    try:
        send(origin + RESOURCE, None, headers={"Sayver-Scopes": scope})
    except error.HTTPError as exc:
        if exc.code not in (401, 405):
            raise
        scheme, _, params = exc.headers.get("WWW-Authenticate", "").partition(" ")
        if scheme.lower() == "bearer":
            challenge = request.parse_keqv_list(request.parse_http_list(params))
            if challenge.get("scope") and set(challenge["scope"].split()) != set(scope.split()):
                raise Reauthorize("scope-mismatch")
            if "resource_metadata" in challenge:
                endpoint = challenge["resource_metadata"]
    root = origin + "/.well-known/oauth-protected-resource"
    if endpoint not in (root, root + RESOURCE):
        raise Failure("unexpected-resource")
    try:
        info = send(endpoint, None)
    except error.HTTPError as exc:
        if exc.code != 404 or endpoint == root:
            raise
        info = send(root, None)
    issuers = info.get("authorization_servers")
    if (
        info.get("resource") != origin + RESOURCE
        or not isinstance(issuers, list)
        or not any(issuer in (origin, origin + "/") for issuer in issuers)
    ):
        raise Failure("unexpected-resource")


def discover(origin, scope):
    resource_metadata(origin, scope)
    try:
        info = send(origin + "/.well-known/oauth-authorization-server", None)
    except error.HTTPError as exc:
        if exc.code != 404:
            raise
        info = send(origin + "/.well-known/openid-configuration", None)
    endpoints = {
        "registration_endpoint": "/register",
        "authorization_endpoint": "/authorize",
        "token_endpoint": "/token",
    }
    if info.get("issuer") != origin or any(info.get(k) != origin + path for k, path in endpoints.items()):
        raise Failure("unexpected-issuer")
    methods = info.get("code_challenge_methods_supported")
    if not isinstance(methods, list) or "S256" not in methods:
        raise Failure("pkce-unsupported")
    return info


def login(host: str, scopes, *, previous=None, expected=None, on_revoked=None):
    origin = check_origin(host)
    if not scopes:
        raise Failure("no-selection")
    if expected and (not previous or expected[:2] != [origin + RESOURCE, previous.get("client_id")]):
        raise Reauthorize("registration-unavailable")
    scope = " ".join(sorted(scopes))
    metadata = discover(origin, scope)
    state = secrets.token_urlsafe(32)
    verifier = secrets.token_urlsafe(64)
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode()
    result = {}

    class Callback(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_GET(self):
            url = parse.urlsplit(self.path)
            query = parse.parse_qs(url.query)
            if (
                self.headers.get("Host") != addr
                or url.path != "/callback"
                or query.get("state") != [state]
                or (metadata.get("authorization_response_iss_parameter_supported") and "iss" not in query)
                or query.get("iss", [origin]) != [origin]
                or not ("code" in query or "error" in query)
            ):
                self.send_error(400)
                return
            result.update(query)
            self.send_response(200)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Referrer-Policy", "no-referrer")
            self.end_headers()
            self.wfile.write(
                ("授权回调已收到，请返回 PersonOS 查看同步结果。" if "code" in query else "已取消。").encode()
            )

    with HTTPServer(("127.0.0.1", 0), Callback) as server:
        addr = "127.0.0.1:" + str(server.server_port)
        redirect = "http://" + addr + "/callback"
        if previous:
            client_id, registration = renew_registration(origin, previous, scope, on_revoked)
        else:
            client_id, registration = register(origin, redirect, scope)
        grant = dict(host=host, resource=origin + RESOURCE, scopes=sorted(scopes), client_id=client_id)
        if registration:
            grant["registration"] = registration
        params = dict(
            client_id=grant["client_id"],
            response_type="code",
            redirect_uri=redirect,
            state=state,
            code_challenge=challenge,
            code_challenge_method="S256",
            scope=scope,
            resource=origin + RESOURCE,
        )
        subprocess.run(
            ["/usr/bin/open", origin + "/authorize?" + parse.urlencode(params)],
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        print("awaiting-consent", flush=True)
        server.timeout = 1
        deadline = time.monotonic() + 310
        while not result and time.monotonic() < deadline:
            server.handle_request()
    if not result.get("code"):
        raise Reauthorize("declined" if result else "consent-timed-out")
    grant["issued"] = int(time.time())
    exchange(
        grant,
        persist=not expected,
        grant_type="authorization_code",
        redirect_uri=redirect,
        code=result["code"][0],
        code_verifier=verifier,
    )
    if expected:
        candidate = Client(grant=grant)
        if not candidate.subject or candidate.subject != expected[2]:
            raise Reauthorize("account-mismatch")
        vault("store", grant)
        candidate.pending = False
        return candidate


class Client:
    def __init__(self, *, grant=None):
        self.grant = vault("load") if grant is None else grant
        self.pending = grant is not None
        self.origin = check_origin(self.grant["host"])
        if self.grant.get("resource") != self.origin + RESOURCE or not self.grant.get("scopes"):
            raise Reauthorize("login-required")
        self.version = "2025-11-25"
        self.ready = 0
        self.calls = 0
        hello = self.rpc(
            "initialize",
            protocolVersion=self.version,
            capabilities={},
            clientInfo={"name": "PersonOS", "version": "1.0"},
        )
        self.version = hello["protocolVersion"]
        self.rpc("notifications/initialized")
        listed = self.rpc("tools/list")
        context = listed.get("_meta", {}).get("ai.sayver/connection", {})
        self.scopes = set(context.get("scopes", []))
        self.subject = context.get("subject")
        expiry = context.get("grant_expires_at")
        self.grant_expires_at = expiry if type(expiry) is int and 0 < expiry < 253370764800 else None
        if self.scopes != set(self.grant["scopes"]):
            raise Reauthorize("scope-mismatch")
        self.zone = source_zone(context.get("timezone")).key
        tools = listed["tools"]
        self.tools = {
            t["name"]
            for t in tools
            if t["name"] in TOOLS
            and t.get("annotations", {}).get("readOnlyHint") is True
            and not t["annotations"].get("destructiveHint")
        }

        self.inputs = {
            t["name"]: t.get("inputSchema", {}).get("properties", {})
            for t in tools
            if t["name"] in self.tools
        }

    def rpc(self, method, **params):
        data = dict(jsonrpc="2.0", method=method, params=params)
        if not method.startswith("notifications/"):
            data["id"] = secrets.token_hex(16)
        time.sleep(max(0, self.ready - time.monotonic()))
        self.ready = time.monotonic() + 0.25
        # Never retry a token exchange. Refresh tokens rotate even if a response is lost.
        if time.time() >= self.grant["until"]:
            if self.pending:
                raise Reauthorize("grant-expired")
            exchange(self.grant, grant_type="refresh_token", refresh_token=self.grant["refresh"])
        headers = {
            "Accept": "application/json, text/event-stream",
            "Authorization": "Bearer " + self.grant["access"],
            "MCP-Protocol-Version": self.version,
        }
        for attempt in range(3):
            self.calls += 1
            try:
                response = send(self.origin + RESOURCE, data, headers=headers)
                break
            except error.HTTPError as exc:
                if exc.code in (401, 403):
                    raise Reauthorize("grant-expired") from None
                if attempt == 2 or exc.code not in (500, 502, 503, 504):
                    raise
            except (error.URLError, ConnectionError, TimeoutError):
                if attempt == 2:
                    raise
            time.sleep(2 ** (attempt + 1))
        if "id" in data and (response.get("id") != data["id"] or "error" in response):
            raise Failure("rpc-response")
        return response.get("result")

    def call(self, name, **args):
        if name not in self.tools:
            raise Failure("scope-" + name)
        result = self.rpc("tools/call", name=name, arguments=args)
        data = result.get("structuredContent")
        if not isinstance(data, dict):
            raise Failure("malformed-" + name)
        if data.get("timezone", self.zone) != self.zone:
            raise Failure("wrong-timezone")
        if result.get("isError"):
            if name == "search" and data.get("status") in {"invalid_cursor", "rate_limited"}:
                return {"status": data["status"]}
            if data.get("status") in {
                "unavailable",
                "pending",
                "review_pending",
                "version_changed",
                "cursor_expired",
            }:
                return {"status": data["status"]}
            raise Failure("query-" + name)
        if name == "play_audio":
            blocks = [b for b in result["content"] if b.get("type") == "audio"]
            if len(blocks) != 1:
                raise Failure("missing-audio")
            data["audio"] = base64.b64decode(blocks[0]["data"], validate=True)
        return data
