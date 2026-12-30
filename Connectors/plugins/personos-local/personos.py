"""Local PersonOS CLI and stdio MCP adapter. Requires Python 3.9+, stdlib only."""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
import threading
from pathlib import Path

# Isolated Python (-I) skips the current directory, user packages and PYTHONPATH.
HERE = Path(__file__).resolve()
sys.path.insert(0, str(HERE.parent))
from access import (  # noqa: E402 - import relative to the isolated launcher
    HOSTS,
    MAX_BODY,
    QUERY_HELP,
    SCOPES,
    TOOL,
    VERSION,
    empty,
    encode,
    error,
    parse_credential,
    read_context,
    request_line,
    result,
    valid_text,
)

MODERN = "2026-07-28"
META = "io.modelcontextprotocol/"
CAPABILITIES = {"tools": {"listChanged": False}}
SERVER_INFO = {"name": "personos-local", "version": VERSION}
LEGACY = ("2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05")


class MCP:
    def __init__(self, client: str | None, credential: tuple[str, bytes] | None = None, plugin=None):
        self.credential = credential
        self.plugin = plugin
        self.client = HOSTS[plugin] if plugin else client
        self.protocol = None
        self.legacy_client = "MCP"
        self.ready = False
        self.pending = {}
        self.lock = threading.Lock()
        self.output = threading.Lock()

    def send(self, response: dict) -> None:
        with self.output:
            sys.stdout.buffer.write(encode(response) + b"\n")
            sys.stdout.buffer.flush()

    def complete(self, request_id, data: dict, version: str) -> None:
        if version == MODERN:
            data["resultType"] = "complete"
        self.send(result(request_id, data))

    def respond(self, request_id, data: dict, version: str) -> None:
        payload = {
            "content": [{"type": "text", "text": encode(data).decode()}],
            "isError": data["status"] != "approved",
        }
        if version == MODERN or version in LEGACY[:2]:
            payload["structuredContent"] = data
        self.complete(request_id, payload, version)

    def worker(self, request_id, line: bytes, cancelled: threading.Event, version: str) -> None:
        data = read_context(line, cancelled.is_set, self.credential)
        with self.lock:
            self.pending.pop(request_id)
            if not cancelled.is_set():
                self.respond(request_id, data, version)

    def submit(self, request_id, params: dict, client: str, version: str) -> None:
        if params.get("name") != TOOL["name"]:
            self.send(error(request_id, -32602, "Unknown tool"))
            return
        try:
            args = params.get("arguments")
            line = request_line(self.client or client, args, self.plugin)
        except ValueError as exc:
            self.send(error(request_id, -32602, str(exc)))
            return
        # Keep the reader free to process cancellation, EOF and ping during approval.
        with self.lock:
            if request_id in self.pending:
                self.send(error(request_id, -32600, "Duplicate active request ID"))
            elif len(self.pending) >= 4:
                self.respond(request_id, empty("busy"), version)
            else:
                cancelled = threading.Event()
                self.pending[request_id] = cancelled
                threading.Thread(
                    target=self.worker, args=(request_id, line, cancelled, version), daemon=True
                ).start()

    def notification(self, method: str, params: dict) -> None:
        if method == "notifications/initialized" and self.protocol:
            self.ready = True
        if method == "notifications/cancelled" and type(params.get("requestId")) in (int, str):
            with self.lock:
                event = self.pending.get(params["requestId"])
                if event:
                    event.set()

    def handle(self, msg: dict) -> None:
        if not isinstance(msg, dict) or msg.get("jsonrpc") != "2.0" or not isinstance(msg.get("method"), str):
            self.send(error(None, -32600, "Invalid request"))
            return
        method, params, rid = msg["method"], msg.get("params", {}), msg.get("id")
        if "id" not in msg:
            if isinstance(params, dict):
                self.notification(method, params)
            return
        if type(rid) not in (str, int):
            self.send(error(None, -32600, "Invalid ID"))
        elif not isinstance(params, dict):
            self.send(error(rid, -32602, "Invalid parameters"))
        elif method == "initialize" and not self.protocol:
            info, version = params.get("clientInfo"), params.get("protocolVersion")
            if not isinstance(info, dict) or not isinstance(version, str):
                self.send(error(rid, -32602, "Missing clientInfo or protocolVersion"))
                return
            client = info.get("name")
            self.legacy_client = client if valid_text(client, 80) else "MCP"
            self.protocol = version if version in LEGACY else LEGACY[0]
            self.send(
                result(
                    rid,
                    {
                        "protocolVersion": self.protocol,
                        "capabilities": CAPABILITIES,
                        "serverInfo": SERVER_INFO,
                    },
                )
            )
        else:
            self.route(rid, method, params)

    def route(self, rid, method: str, params: dict) -> None:
        meta = params.get("_meta", {})
        if not isinstance(meta, dict):
            self.send(error(rid, -32602, "Invalid metadata"))
            return
        # Modern MCP requests have independent versions and client identities.
        if META + "protocolVersion" in meta or not self.ready:
            version = meta.get(META + "protocolVersion")
            info = meta.get(META + "clientInfo", {})
            if (
                not isinstance(version, str)
                or not isinstance(meta.get(META + "clientCapabilities"), dict)
                or not isinstance(info, dict)
            ):
                self.send(error(rid, -32602, "Provide MCP request metadata or initialize first"))
                return
            if version != MODERN:
                reply = error(rid, -32022, "Unsupported protocol version")
                reply["error"]["data"] = {"supported": [MODERN, *LEGACY], "requested": version}
                self.send(reply)
                return
            name = info.get("name")
            client = name if valid_text(name, 80) else "MCP"
        else:
            version, client = self.protocol, self.legacy_client

        if method == "server/discover" and version == MODERN:
            self.complete(
                rid,
                {
                    "supportedVersions": [MODERN, *LEGACY],
                    "ttlMs": 60000,  # Cache the static discovery metadata only, never approvals.
                    "cacheScope": "private",
                    "capabilities": CAPABILITIES,
                    "_meta": {META + "serverInfo": SERVER_INFO},
                },
                version,
            )
        elif method == "ping":
            self.complete(rid, {}, version)
        elif method == "tools/list":
            self.complete(rid, {"tools": [TOOL]}, version)
        elif method == "tools/call":
            self.submit(rid, params, client, version)
        else:
            self.send(error(rid, -32601, "Method not found"))

    def serve(self) -> None:
        try:
            while line := sys.stdin.buffer.readline(MAX_BODY + 1):
                if len(line) > MAX_BODY:
                    self.send(error(None, -32600, "Request too large"))
                    return
                try:
                    msg = json.loads(line.decode())
                    encode(msg)  # Reject isolated surrogates and non-finite numbers.
                except (ValueError, RecursionError):
                    self.send(error(None, -32700, "Malformed JSON"))
                    continue
                self.handle(msg)
        finally:
            with self.lock:
                for cancellation in self.pending.values():
                    cancellation.set()


def config(style: str, client: str | None, variable: str | None = None) -> str:
    args = ["-IB", str(HERE), "mcp"]
    if client:
        args += ["--client", client]
    if variable:
        args += ["--credential-env", variable]
    command = "/usr/bin/python3"
    if style == "codex":
        return (
            f'[mcp_servers.personos_local]\ncommand = "{command}"\n'
            f"args = {json.dumps(args, ensure_ascii=False)}\ntool_timeout_sec = 120"
            + (f"\nenv_vars = {json.dumps([variable])}" if variable else "")
        )
    key = "servers" if style == "vscode" else "mcpServers"
    options = {"command": command, "args": args}
    if style == "vscode":
        options["type"] = "stdio"
    return json.dumps({key: {"personos_local": options}}, indent=2, ensure_ascii=False)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    read = commands.add_parser("read", help="Request owner-approved excerpts")
    read.add_argument("--purpose", required=True)
    read.add_argument("--query", default="", help=QUERY_HELP)
    read.add_argument("--scope", choices=SCOPES, default="all")
    read.add_argument("--limit", type=int, default=5)
    mcp = commands.add_parser("mcp", help="Serve MCP over stdio")
    setup = commands.add_parser("config", help="Print MCP configuration without changing any files")
    setup.add_argument("--format", choices=("json", "vscode", "codex"), default="json")
    a2a = commands.add_parser("a2a", help="Serve A2A 1.0 on loopback with PERSONOS_A2A_TOKEN")
    a2a.add_argument("--port", type=int, default=47830)
    for sub in (mcp, setup, read, a2a):
        sub.add_argument("--client", help="Self-reported label displayed on requests")
    for sub in (mcp, setup, read):
        sub.add_argument(
            "--credential-env", metavar="NAME", help="Read an AI credential from this environment variable"
        )
    mcp.add_argument("--codex-plugin", action="store_true", help=argparse.SUPPRESS)
    mcp.add_argument("--plugin", choices=HOSTS, help=argparse.SUPPRESS)
    args = parser.parse_args()
    variable = getattr(args, "credential_env", None)
    if variable is not None and not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]{0,79}", variable):
        parser.error("Expected an environment variable name, never pass a secret as an argument")
    codex = getattr(args, "codex_plugin", False) or getattr(args, "plugin", None) == "codex"
    if codex and variable is None and "PERSONOS_CODEX_TOKEN" in os.environ:
        variable = "PERSONOS_CODEX_TOKEN"
    credential = None
    if variable is not None and args.command != "config":
        try:
            credential = parse_credential(os.environ.pop(variable, ""))
        except ValueError:
            parser.error("AI credential missing or malformed. Check the connector's environment.")

    if args.client is not None and not valid_text(args.client, 80):
        parser.error("Use a single line for --client (1–80)")
    if args.command == "read":
        try:
            line = request_line(
                args.client or "CLI",
                {
                    "purpose": args.purpose,
                    "scope": args.scope,
                    "query": args.query,
                    "limit": args.limit,
                },
            )
        except ValueError as exc:
            parser.error(str(exc))
        data = read_context(line, credential=credential)
        sys.stdout.buffer.write(encode(data) + b"\n")
        return 0 if data["status"] == "approved" else 1
    if args.command == "config":
        print(config(args.format, args.client, variable))
    elif args.command == "mcp":
        MCP(args.client, credential, args.plugin).serve()
    else:
        from agent import serve

        try:
            serve(args.port, args.client or "A2A")
        except (ValueError, OSError) as exc:
            parser.error(str(exc))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        sys.exit(130)
