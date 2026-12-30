"""Opt-in A2A 1.0 JSON-RPC agent on IPv4 loopback. No task or history store."""

from __future__ import annotations

import hmac
import json
import os
import select
import sys
import threading
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from access import (
    MAX_BODY,
    ORIGINAL_SEARCH,
    TOOL,
    VERSION,
    encode,
    error,
    read_context,
    request_line,
    result,
    valid_text,
)


def card(authority: str) -> dict:
    return {
        "name": "PersonOS",
        "description": "Search PersonOS on this Mac. A2A requests require manual approval each time.",
        "version": VERSION,
        "supportedInterfaces": [
            {"url": f"http://{authority}/a2a", "protocolBinding": "JSONRPC", "protocolVersion": "1.0"}
        ],
        "capabilities": {"streaming": False, "pushNotifications": False},
        "securitySchemes": {"local": {"httpAuthSecurityScheme": {"scheme": "Bearer"}}},
        "securityRequirements": [{"schemes": {"local": {"list": []}}}],
        "defaultInputModes": ["application/json", "text/plain"],
        "defaultOutputModes": ["application/json", "text/plain"],
        "skills": [
            {
                "id": TOOL["name"],
                "name": "Request context",
                "description": (
                    "Send one text query or a data part with purpose and optional query, scope "
                    "(all, note, web, file, audio, session, memory, library, matter, goal, person, day) "
                    "and limit (1–20). " + ORIGINAL_SEARCH
                ),
                "examples": ["蓝鲸展 开放时间"],
                "tags": ["context", "read", "approval"],
            }
        ],
    }


def message_response(rpc: dict, version: str, client: str, disconnected) -> dict:
    if not isinstance(rpc, dict) or rpc.get("jsonrpc") != "2.0" or type(rpc.get("id")) not in (str, int):
        return error(None, -32600, "Invalid request")
    rid = rpc["id"]
    if version != "1.0":
        return error(rid, -32009, "Set A2A-Version to 1.0")
    if rpc.get("method") != "SendMessage":
        return error(rid, -32601, "Only SendMessage is supported")
    params = rpc.get("params")
    if not isinstance(params, dict) or not isinstance(params.get("message"), dict):
        return error(rid, -32602, "Missing message")
    message, config = params["message"], params.get("configuration", {})
    if not isinstance(config, dict) or params.get("tenant"):
        return error(rid, -32602, "Invalid configuration or tenant")
    if message.get("taskId"):
        return error(rid, -32001, "Task not found")
    if config.get("pushNotificationConfig") is not None:
        return error(rid, -32003, "Push notifications are unavailable")
    if config.get("returnImmediately"):
        return error(rid, -32004, "Only synchronous replies are supported")
    if message.get("role") != "ROLE_USER" or not valid_text(message.get("messageId"), 256):
        return error(rid, -32602, "Expected ROLE_USER and messageId")
    context = message.get("contextId", str(uuid.uuid4()))
    parts = message.get("parts")
    if (
        not valid_text(context, 256)
        or not isinstance(parts, list)
        or len(parts) != 1
        or not isinstance(parts[0], dict)
    ):
        return error(rid, -32602, "Expected one part and an optional contextId")
    part = parts[0]
    content = part.keys() & {"text", "data", "raw", "url"}
    if content == {"data"}:
        args = part["data"]
        # google.protobuf.Value represents all numbers as doubles (e.g. 1.0).
        if isinstance(args, dict) and isinstance(args.get("limit"), float) and args["limit"].is_integer():
            args = {**args, "limit": int(args["limit"])}
    elif content == {"text"} and valid_text(part["text"], 256):
        args = {"purpose": "查找与 Agent 提供的搜索词相关的原件", "query": part["text"]}
    else:
        return error(rid, -32005, "Expected a data object or a non-empty text query")
    modes = config.get("acceptedOutputModes") or ["application/json"]
    if not isinstance(modes, list) or not ("application/json" in modes or "text/plain" in modes):
        return error(rid, -32005, "Expected application/json or text/plain")
    try:
        line = request_line(client, args)
    except ValueError as exc:
        return error(rid, -32602, str(exc))
    data = read_context(line, disconnected)
    output = (
        {"data": data, "mediaType": "application/json"}
        if "application/json" in modes
        else {"text": encode(data).decode(), "mediaType": "text/plain"}
    )
    return result(
        rid,
        {
            "message": {
                "role": "ROLE_AGENT",
                "messageId": str(uuid.uuid4()),
                "contextId": context,
                "parts": [output],
            }
        },
    )


class Handler(BaseHTTPRequestHandler):
    server_version = "PersonOS"
    sys_version = ""
    timeout = 5

    def log_message(self, *args):
        # Never write request headers, text, or paths to logs.
        pass

    def respond(self, code: int, data: dict):
        body = encode(data)
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Connection", "close")
        if code == 401:
            self.send_header("WWW-Authenticate", 'Bearer realm="PersonOS"')
        self.end_headers()
        self.wfile.write(body)

    def local(self):
        return self.headers.get_all("Host") == [self.server.authority] and not any(
            name in self.headers for name in ("Origin", "Sec-Fetch-Site", "Forwarded", "X-Forwarded-For")
        )

    def do_GET(self):
        if not self.local():
            self.respond(403, {"error": "Local clients only"})
        elif self.path == "/.well-known/agent-card.json":
            self.respond(200, card(self.server.authority))
        else:
            self.respond(404, {})

    def disconnected(self):
        # One HTTP request per socket. EOF or extra pipelined data cancels approval.
        return bool(select.select([self.connection], [], [], 0)[0])

    def do_POST(self):
        if not self.local():
            return self.respond(403, {"error": "Local clients only"})
        if self.path != "/a2a":
            return self.respond(404, {})
        headers = self.headers.get_all("Authorization", [])
        if len(headers) != 1 or not hmac.compare_digest(headers[0].encode(), self.server.authorization):
            return self.respond(401, {"error": "Bearer token required"})
        if len(self.headers.get_all("Content-Type", [])) != 1 or self.headers.get_content_type() not in (
            "application/json",
            "application/a2a+json",
        ):
            return self.respond(415, {})
        lengths = self.headers.get_all("Content-Length", [])
        if (
            "Transfer-Encoding" in self.headers
            or len(lengths) != 1
            or not lengths[0].isdecimal()
            or len(lengths[0]) > 6
            or not 0 < int(lengths[0]) <= MAX_BODY
        ):
            return self.respond(400, {})
        body = self.rfile.read(int(lengths[0]))
        if len(body) != int(lengths[0]):
            return
        try:
            rpc = json.loads(body.decode())
            encode(rpc)
        except (ValueError, RecursionError):
            return self.respond(200, error(None, -32700, "Malformed JSON"))
        versions = self.headers.get_all("A2A-Version", [])
        version = versions[0] if len(versions) == 1 else ""
        payload = message_response(rpc, version, self.server.client, self.disconnected)
        if not self.disconnected():
            self.respond(200, payload)


class LocalAgent(ThreadingHTTPServer):
    def __init__(self, port: int, client: str, token: str):
        if not 0 <= port <= 65535:
            raise ValueError("Invalid port")
        if not 32 <= len(token) <= 256 or any(not 33 <= ord(c) <= 126 for c in token):
            raise ValueError("Set PERSONOS_A2A_TOKEN to a random token of 32–256 visible ASCII characters")
        self.client = client
        self.authorization = f"Bearer {token}".encode()
        self.slots = threading.BoundedSemaphore(12)
        super().__init__(("127.0.0.1", port), Handler)
        self.authority = f"127.0.0.1:{self.server_port}"

    def process_request(self, request, client_address):
        if not self.slots.acquire(blocking=False):
            self.shutdown_request(request)
            return
        super().process_request(request, client_address)

    def process_request_thread(self, request, client_address):
        try:
            super().process_request_thread(request, client_address)
        finally:
            self.slots.release()


def serve(port: int, client: str):
    with LocalAgent(port, client, os.environ.pop("PERSONOS_A2A_TOKEN", "")) as server:
        print(f"http://{server.authority}/.well-known/agent-card.json", file=sys.stderr, flush=True)
        server.serve_forever()
