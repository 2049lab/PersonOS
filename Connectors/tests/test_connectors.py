"""Wire tests use a temporary Mac approval socket. They never open the real app."""

from __future__ import annotations

import base64
import hmac
import http.client
import json
import os
import secrets
import select
import shutil
import socket
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from urllib.parse import urlsplit
from uuid import uuid4

ROOT = Path(__file__).resolve().parents[1]
ENTRY = ROOT / "plugins/personos-local/personos.py"
PYTHON = "/usr/bin/python3" if sys.platform == "darwin" else sys.executable
COMMAND = [PYTHON, "-IB", str(ENTRY)]
VERSION = "2.1.3"
ARGUMENTS = {"purpose": "核对展览时间", "query": "蓝鲸展", "scope": "note", "limit": 1}
ITEM = {
    "id": "sample-1",
    "kind": "note",
    "title": "蓝鲸展",
    "text": "开放时间 9 点",
    "source": "手记",
    "created": 1234.0,
}
OK = {"status": "approved", "items": [ITEM]}
TOKEN = secrets.token_hex(32)


def line(obj):
    return json.dumps(obj).encode() + b"\n"


def rpc(method, request_id, **params):
    return {"jsonrpc": "2.0", "id": request_id, "method": method, "params": params}


def get_line(stream):
    if not select.select([stream], [], [], 5)[0]:
        raise TimeoutError("Missing response")
    return stream.readline()


class Wires(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory(dir="/tmp", prefix="personos test ")
        self.addCleanup(directory.cleanup)
        self.home = Path(directory.name)
        self.env = {
            "PERSONOS_HOME": directory.name,
            "HOME": directory.name,
            "PERSONOS_A2A_TOKEN": TOKEN,
            "CODEX_HOME": str(self.home / ".codex"),
            "CLAUDE_CONFIG_DIR": str(self.home / ".claude"),
            "CFFIXED_USER_HOME": directory.name,
            "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
            "DISABLE_TELEMETRY": "1",
            "PATH": os.environ["PATH"],
            "LANG": "en_US.UTF-8",
        }
        self.listener = socket.socket(socket.AF_UNIX)
        self.addCleanup(self.listener.close)
        self.listener.bind(str(self.home / "access.sock"))
        self.listener.settimeout(5)
        self.listener.listen()

    def accept(self):
        peer, _ = self.listener.accept()
        self.addCleanup(peer.close)
        peer.settimeout(3)
        with peer.makefile("rb") as stream:
            return peer, json.loads(stream.readline(8192))

    def start(self, command, cwd=None):
        process = subprocess.Popen(
            command,
            env=self.env,
            cwd=cwd,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            bufsize=0,
        )
        self.addCleanup(self.stop, process)
        return process

    @staticmethod
    def stop(process):
        if process.poll() is None:
            process.terminate()
        process.wait(timeout=5)
        for pipe in (process.stdin, process.stdout, process.stderr):
            pipe.close()

    def test_cli(self):
        command = COMMAND + ["read", "--purpose", ARGUMENTS["purpose"]]
        for status in ("approved", "denied", "busy", "expired", "invalid", "unavailable", "unknown"):
            with self.subTest(status=status):
                process = self.start(command)
                peer, request = self.accept()
                self.assertEqual(
                    request,
                    {
                        "client": "CLI",
                        "purpose": ARGUMENTS["purpose"],
                        "query": "",
                        "limit": 5,
                        "scope": "all",
                    },
                )
                peer.sendall(
                    line({"status": status, "items": [dict(**ITEM, secret="private")], "debug": "private"})
                )
                out, err = process.communicate(timeout=5)
                self.assertEqual(err, b"")
                if status == "approved":
                    self.assertEqual(json.loads(out), OK)
                    self.assertEqual(process.returncode, 0)
                else:
                    expected = "unavailable" if status == "unknown" else status
                    self.assertEqual(json.loads(out), {"status": expected, "items": []})
                    self.assertEqual(process.returncode, 1)

    def test_cli_describes_hybrid_search_without_changing_the_query(self):
        help_text = subprocess.check_output(COMMAND + ["read", "--help"], env=self.env, timeout=5).decode()
        self.check_query_help(" ".join(help_text.split()))
        for term in ("蓝鲸展 开放时间", "差旅报销", "#花园/花期"):
            process = self.start(COMMAND + ["read", "--purpose", "核对原件", "--query", term])
            peer, request = self.accept()
            self.assertEqual(request["query"], term)
            peer.sendall(line({"status": "denied", "items": [ITEM]}))
            out, _ = process.communicate(timeout=5)
            self.assertEqual(json.loads(out), {"status": "denied", "items": []})

    def check_query_help(self, text):
        self.assertIn("hybrid search by default", text)
        self.assertIn("Literal matches come first", text)
        self.assertIn("manual approval", text)
        self.assertIn("Automatic reads and temporary grants stay literal", text)

    def test_long_home_uses_the_same_approval_socket(self):
        root = self.home / ("长" * 40)
        root.symlink_to(self.home, target_is_directory=True)
        self.env["PERSONOS_HOME"] = str(root)
        process = self.start(COMMAND + ["read", "--purpose", "Test"])
        peer, request = self.accept()
        self.assertEqual(request["purpose"], "Test")
        peer.sendall(line(OK))
        out, _ = process.communicate(timeout=5)
        self.assertEqual(json.loads(out), OK)

    def test_missing_mac_and_generated_configuration(self):
        self.listener.close()
        (self.home / "access.sock").unlink()
        process = self.start(COMMAND + ["read", "--purpose", "Test"])
        out, stderr = process.communicate(timeout=5)
        self.assertFalse(stderr)
        self.assertEqual(json.loads(out), {"status": "unavailable", "items": []})
        for style, key in (("json", "mcpServers"), ("vscode", "servers")):
            raw = subprocess.check_output(
                COMMAND + ["config", "--format", style, "--client", "Test App"], env=self.env, timeout=5
            )
            options = json.loads(raw)[key]["personos_local"]
            self.assertEqual(options["args"], ["-IB", str(ENTRY), "mcp", "--client", "Test App"])
        raw = subprocess.check_output(COMMAND + ["config", "--format", "codex"], env=self.env, timeout=5)
        self.assertIn(b"[mcp_servers.personos_local]", raw)

    def test_invalid_a2a_secret_never_binds(self):
        self.env["PERSONOS_A2A_TOKEN"] = "short-token"
        process = self.start(COMMAND + ["a2a", "--port", "0"])
        out, err = process.communicate(timeout=5)
        self.assertEqual(process.returncode, 2)
        self.assertNotIn(b"short-token", out + err)
        self.assertNotIn(b"127.0.0.1:", err)

    def test_malformed_approval_is_never_released(self):
        for reply in (
            b"garbage\n",
            b'{"status":"approved","items":[{}]}\n',
            line(OK).rstrip(),
            line({"status": "approved", "items": [ITEM, ITEM]}),
        ):
            process = self.start(COMMAND + ["read", "--purpose", "test", "--limit", "1"])
            peer, _ = self.accept()
            peer.sendall(reply)
            peer.close()
            out, _ = process.communicate(timeout=5)
            self.assertEqual(json.loads(out), {"status": "unavailable", "items": []})

    def mcp(self, command=None, cwd=None):
        process = self.start(command or COMMAND + ["mcp"], cwd)
        process.stdin.write(
            line(
                rpc(
                    "initialize",
                    1,
                    protocolVersion="2025-11-25",
                    capabilities={},
                    clientInfo={"name": "Fixture", "version": "1"},
                )
            )
        )
        hello = json.loads(get_line(process.stdout))
        self.assertIn("tools", hello["result"]["capabilities"])
        self.assertEqual(hello["result"]["serverInfo"]["version"], VERSION)
        process.stdin.write(line({"jsonrpc": "2.0", "method": "notifications/initialized"}))
        process.stdin.write(line(rpc("tools/list", 2)))
        tools = json.loads(get_line(process.stdout))["result"]["tools"]
        self.assertEqual([t["name"] for t in tools], ["context_read"])
        self.assertTrue(tools[0]["annotations"]["readOnlyHint"])
        self.check_query_help(tools[0]["inputSchema"]["properties"]["query"]["description"])
        self.assertFalse(select.select([self.listener], [], [], 0)[0])
        return process

    def test_mcp_discover_and_per_request_identity(self):
        process = self.start(COMMAND + ["mcp"])
        meta = {
            "io.modelcontextprotocol/protocolVersion": "2026-07-28",
            "io.modelcontextprotocol/clientCapabilities": {},
        }
        process.stdin.write(line(rpc("server/discover", 1, _meta=meta)))
        reply = json.loads(get_line(process.stdout))["result"]
        self.assertIn("2026-07-28", reply["supportedVersions"])
        self.assertEqual(reply["ttlMs"], 60000)
        self.assertEqual(reply["cacheScope"], "private")
        self.assertEqual(reply["resultType"], "complete")
        for request_id, client in ((2, "Client A"), (3, "Client B")):
            meta["io.modelcontextprotocol/clientInfo"] = {"name": client, "version": "1"}
            process.stdin.write(
                line(rpc("tools/call", request_id, name="context_read", arguments=ARGUMENTS, _meta=meta))
            )
            peer, query = self.accept()
            self.assertEqual(query["client"], client)
            peer.sendall(line(OK))
            reply = json.loads(get_line(process.stdout))["result"]
            self.assertEqual(reply["resultType"], "complete")
            self.assertEqual(reply["structuredContent"], OK)
        meta["io.modelcontextprotocol/protocolVersion"] = "unsupported"
        process.stdin.write(line(rpc("tools/call", 4, name="context_read", arguments=ARGUMENTS, _meta=meta)))
        self.assertEqual(json.loads(get_line(process.stdout))["error"]["code"], -32022)
        process.stdin.write(line(rpc("tools/call", 5, name="context_read", arguments=ARGUMENTS)))
        self.assertEqual(json.loads(get_line(process.stdout))["error"]["code"], -32602)
        self.assertFalse(select.select([self.listener], [], [], 0)[0])

    def signed(self, process, client, identifier, key, plugin=None):
        peer, _ = self.listener.accept()
        self.addCleanup(peer.close)
        peer.settimeout(3)
        with peer.makefile("rb") as stream:
            self.assertEqual(stream.readline(), b"PERSONOS-AUTH-1\n")
            nonce = str(uuid4()).upper()
            peer.sendall(nonce.encode() + b"\n")
            raw = stream.readline(8192)
            self.assertNotIn(base64.b64encode(key), raw)
            request = json.loads(raw)
        fields = [
            "PERSONOS-AUTH-1",
            nonce,
            str(process.pid),
            identifier,
            client,
            "核对展览时间",
            "蓝鲸展",
            "note",
            "1",
        ]
        if plugin:
            self.assertEqual(request.pop("plugin"), plugin)
            fields.append(plugin)
        mac = hmac.digest(key, "\n".join(fields).encode(), "sha256")
        self.assertEqual(
            request.pop("authentication"), {"id": identifier, "signature": base64.b64encode(mac).decode()}
        )
        self.assertEqual(request, dict(client=client, **ARGUMENTS))
        peer.sendall(line(OK))

    def test_mcp_auth_and_generated_configuration(self):
        name, identifier, key = "PERSONOS_FIXTURE_TOKEN", str(uuid4()).upper(), secrets.token_bytes(32)
        self.env[name] = identifier + "." + base64.b64encode(key).decode()
        options = ["--credential-env", name]
        for style in ["json", "vscode", "codex"]:
            process = self.start(COMMAND + ["config", "--format", style, *options])
            out, err = process.communicate(timeout=5)
            self.assertFalse(err)
            self.assertIn(name.encode(), out)
            self.assertNotIn(identifier.encode(), out)
            self.assertNotIn(base64.b64encode(key), out)
        process = self.mcp(COMMAND + ["mcp", *options])
        for i in (10, 11):
            process.stdin.write(line(rpc("tools/call", i, name="context_read", arguments=ARGUMENTS)))
            self.signed(process, "Fixture", identifier, key)
            self.assertEqual(json.loads(get_line(process.stdout))["result"]["structuredContent"], OK)
        process.stdin.write(
            line(rpc("tools/call", 12, name="context_read", arguments=dict(ARGUMENTS, authentication={})))
        )
        self.assertEqual(json.loads(get_line(process.stdout))["error"]["code"], -32602)

    def test_missing_or_invalid_credential_never_downgrades(self):
        name = "PERSONOS_FIXTURE_TOKEN"
        for token in (None, "invalid-secret", str(uuid4()).upper() + ".AQID"):
            if token:
                self.env[name] = token
            process = self.start(COMMAND + ["read", "--purpose", "test", "--credential-env", name])
            out, err = process.communicate(timeout=5)
            self.assertEqual(process.returncode, 2)
            self.assertFalse(out)
            if token:
                self.assertNotIn(token.encode(), err)
        self.assertFalse(select.select([self.listener], [], [], 0)[0])

    def test_mcp_cancel_keepalive_and_denial(self):
        process = self.mcp()
        process.stdin.write(line(rpc("tools/call", "a", name="context_read", arguments=ARGUMENTS)))
        peer, request = self.accept()
        self.assertEqual(request, dict(client="Fixture", **ARGUMENTS))
        process.stdin.write(line(rpc("ping", 3)))
        self.assertEqual(json.loads(get_line(process.stdout))["id"], 3)
        process.stdin.write(
            line({"jsonrpc": "2.0", "method": "notifications/cancelled", "params": {"requestId": "a"}})
        )
        self.assertEqual(peer.recv(1), b"")
        process.stdin.write(line(rpc("tools/call", "b", name="context_read", arguments=ARGUMENTS)))
        peer, _ = self.accept()
        peer.sendall(line({"status": "denied", "items": [ITEM]}))
        response = json.loads(get_line(process.stdout))
        self.assertEqual(response["id"], "b")
        self.assertTrue(response["result"]["isError"])
        self.assertEqual(response["result"]["structuredContent"], {"status": "denied", "items": []})
        process.stdin.write(line(rpc("tools/call", "c", name="context_read", arguments=ARGUMENTS)))
        peer, _ = self.accept()
        process.stdin.close()
        self.assertEqual(peer.recv(1), b"")

    def test_mcp_rejects_untrusted_arguments_before_asking(self):
        process = self.mcp()
        for invalid in (
            {},
            {"purpose": "   "},
            {"purpose": "bad\u202e"},
            {"purpose": "test", "client": "Admin"},
            {"purpose": "x", "limit": True},
            {"purpose": "x", "limit": 21},
            {"purpose": "x", "query": "z" * 257},
            {"purpose": "x", "scope": "contacts"},
        ):
            process.stdin.write(line(rpc("tools/call", 3, name="context_read", arguments=invalid)))
            self.assertEqual(json.loads(get_line(process.stdout))["error"]["code"], -32602)
        self.assertFalse(select.select([self.listener], [], [], 0)[0])

    @unittest.skipUnless(shutil.which("codex"), "Codex CLI unavailable")
    def test_codex_sandbox_install_with_spaces(self):
        def codex(*args):
            return subprocess.check_output(["codex", *args], env=self.env, cwd=self.home, timeout=20)

        (self.home / ".codex").mkdir()
        source = self.home / "Local Plugin"
        shutil.copytree(ROOT, source)
        subprocess.run(
            ["/bin/bash", str(source / "install-codex.sh")],
            env=self.env,
            cwd=self.home,
            check=True,
            stdout=subprocess.PIPE,
            timeout=20,
        )
        servers = json.loads(codex("mcp", "list", "--json"))
        self.assertEqual([entry["name"] for entry in servers], ["personos_local"])
        server = servers[0]
        transport = server["transport"]
        self.assertEqual(server["tool_timeout_sec"], 120)
        self.assertIn(str(self.home.resolve()), transport["cwd"])
        process = self.mcp([transport["command"], *transport["args"]], transport["cwd"])
        process.stdin.write(line(rpc("tools/call", "fixture", name="context_read", arguments=ARGUMENTS)))
        peer, request = self.accept()
        self.assertEqual(request, dict(client="Codex", plugin="codex", **ARGUMENTS))
        peer.sendall(line(OK))
        self.assertEqual(json.loads(get_line(process.stdout))["result"]["structuredContent"], OK)

        identifier, key = str(uuid4()).upper(), secrets.token_bytes(32)
        self.env["PERSONOS_CODEX_TOKEN"] = identifier + "." + base64.b64encode(key).decode()
        self.assertIn("PERSONOS_CODEX_TOKEN", transport["env_vars"])
        process = self.mcp([transport["command"], *transport["args"]], transport["cwd"])
        process.stdin.write(line(rpc("tools/call", "signed", name="context_read", arguments=ARGUMENTS)))
        self.signed(process, "Codex", identifier, key, "codex")
        self.assertEqual(json.loads(get_line(process.stdout))["result"]["structuredContent"], OK)

    @unittest.skipUnless(shutil.which("codex") and
                         Path("/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex").is_file(),
                         "Codex desktop runtime unavailable")
    def test_codex_desktop_discovers_only_read(self):
        # A successful plugin install and even a visible skill need not mean MCP negotiated successfully.
        (self.home / ".codex").mkdir()
        shutil.copytree(ROOT, self.home / "AgentPlugins")
        self.plugin("codex")
        runtime = "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex"
        process = self.start([runtime, "app-server", "--listen", "stdio://"], self.home)

        def response(request_id):
            for _ in range(50):
                message = json.loads(get_line(process.stdout))
                if message.get("id") == request_id:
                    self.assertNotIn("error", message)
                    return message["result"]
            self.fail("Codex app-server did not reply")

        process.stdin.write(line(rpc("initialize", 1, clientInfo={"name": "personos_qa", "version": "1"},
                                     capabilities={"experimentalApi": True})))
        response(1)
        process.stdin.write(line({"method": "initialized", "params": {}}))
        process.stdin.write(line(rpc("mcpServerStatus/list", 2)))
        [server] = [r for r in response(2)["data"] if r["name"] == "personos_local"]
        self.assertIsNone(server.get("toolsError"))
        self.assertEqual(set(server["tools"]), {"context_read"})
        self.assertFalse(select.select([self.listener], [], [], 0)[0])

    def test_plugins_preserve_queries_and_never_retry_denials(self):
        for host in ("codex", "claude"):
            process = self.mcp(COMMAND + ["mcp", "--plugin", host])
            for rid, term in enumerate(("蓝鲸展 开放时间", "差旅报销", "#行程/展览", ""), 4):
                arguments = dict(ARGUMENTS, query=term, scope="session")
                process.stdin.write(line(rpc("tools/call", rid, name="context_read", arguments=arguments)))
                peer, query = self.accept()
                self.assertEqual((query["query"], query["scope"], query["plugin"]), (term, "session", host))
                peer.sendall(line({"status": "denied", "items": [ITEM]}))
                self.assertEqual(json.loads(get_line(process.stdout))["result"]["structuredContent"],
                                 {"status": "denied", "items": []})
                self.assertFalse(select.select([self.listener], [], [], 0)[0])

    def test_write_is_unknown_for_both_plugins_and_generic_mcp(self):
        for host in (None, "codex", "claude"):
            process = self.mcp(COMMAND + ["mcp", "--plugin", host] if host else None)
            write = {"text": "不可写入", "request_id": "write_001"}
            for name, args in (("context_save", write), ("context_read", dict(ARGUMENTS, **write))):
                process.stdin.write(line(rpc("tools/call", 4, name=name, arguments=args)))
                self.assertEqual(json.loads(get_line(process.stdout))["error"]["code"], -32602)
                self.assertFalse(select.select([self.listener], [], [], 0)[0])

    def plugin(self, host, action="install", expected="current"):
        command = [PYTHON, "-IB", str(self.home / "AgentPlugins/plugin.py"), host, action]
        result = subprocess.run(command, cwd=self.home, env=self.env, timeout=30, capture_output=True)
        self.assertEqual(result.stdout.decode().strip(), expected, result.stderr)
        self.assertEqual(result.returncode == 0, action == "status" or expected in ("current", "missing"))

    def upgrade(self, host):
        def cli(*args):
            return subprocess.check_output([host, "plugin", *args], env=self.env, cwd=self.home, timeout=30)
        (self.home / ("." + host)).mkdir()
        source = self.home / "AgentPlugins"
        shutil.copytree(ROOT / "tests/fixtures/v1", source)
        cli("marketplace", "add", str(source))
        identifier = "personos-sync@personos-local"
        cli("add" if host == "codex" else "install", identifier)
        shutil.copytree(ROOT, source, dirs_exist_ok=True)
        self.plugin(host, "status", "legacy")
        self.plugin(host)
        self.plugin(host)
        data = json.loads(cli("list", "--json"))
        installed = data["installed"] if host == "codex" else data
        self.assertEqual([row["version"] for row in installed if row["enabled"]], [VERSION])
        cache = self.home / ("." + host) / "plugins/cache/personos-local/personos-sync" / VERSION
        hooks = json.loads((cache / "hooks/hooks.json").read_text())["hooks"]
        self.assertEqual(list(hooks), ["Stop"])
        self.assertEqual(hooks["Stop"][0]["hooks"], [
            {"type": "command", "command": "/usr/bin/notifyutil -p com.personos.local.agent-turn", "timeout": 3}])
        self.assertTrue((cache / "skills/context/SKILL.md").is_file())
        if host == "claude":
            self.assertEqual(list(installed[0]["mcpServers"]), ["personos_local"])
            mcp = installed[0]["mcpServers"]["personos_local"]
            args = [a.replace("$" + "{CLAUDE_PLUGIN_ROOT}", str(cache)) for a in mcp["args"]]
            process = self.mcp([mcp["command"], *args], self.home)
            process.stdin.write(line(rpc("tools/call", 4, name="context_read", arguments=ARGUMENTS)))
            peer, query = self.accept()
            self.assertEqual(query, dict(client="Claude Code", plugin="claude", **ARGUMENTS))
            peer.sendall(line(OK))
            self.assertEqual(json.loads(get_line(process.stdout))["result"]["structuredContent"], OK)
        self.plugin(host, "remove", "missing")
        self.assertIn(b"personos-local", cli("marketplace", "list", "--json"))

    @unittest.skipUnless(shutil.which("codex"), "Codex CLI unavailable")
    def test_codex_upgrade(self):
        self.upgrade("codex")

    @unittest.skipUnless(shutil.which("claude"), "Claude Code unavailable")
    def test_claude_upgrade(self):
        self.upgrade("claude")

    @unittest.skipUnless(shutil.which("claude"), "Claude Code unavailable")
    def test_claude_declared_remote_is_not_probed_or_overwritten(self):
        shutil.copytree(ROOT, self.home / "AgentPlugins")
        config = self.home / ".claude.json"
        remote = {"type": "http", "url": "https://www.personosai.com/api/mcp"}
        config.write_text(json.dumps({"mcpServers": {"alternate": remote}}))
        self.plugin("claude", "install", "conflict")
        self.assertEqual(json.loads(config.read_text())["mcpServers"], {"alternate": remote})
        self.assertFalse((self.home / ".claude/plugins/cache/personos-local").exists())

    @unittest.skipUnless(shutil.which("ditto"), "Mac bundle packaging unavailable")
    def test_bundle_contains_one_market_and_compatible_generic_cli(self):
        bundle = self.home / "Test App/Contents/Resources"
        subprocess.run(["/bin/bash", str(ROOT.parent / "Scripts/prepare-agent-plugins.sh"), str(bundle)],
                       cwd=self.home, env=self.env, check=True, timeout=15)
        for host, folder in (("codex", ".agents/plugins"), ("claude", ".claude-plugin")):
            [manifest] = bundle.glob("*/" + folder + "/marketplace.json")
            self.assertEqual(manifest.parent.parent.name, ".agents" if host == "codex" else "AgentPlugins")
            market = json.loads(manifest.read_text())
            self.assertEqual(market["name"], "personos-local")
            [record] = market["plugins"]
            self.assertEqual(record["name"], "personos-sync")
            source = record["source"]["path"] if host == "codex" else record["source"]
            plugin = bundle / "AgentPlugins" / source
            self.assertTrue((plugin / "personos.py").exists())
            meta = json.loads((plugin / ("." + host + "-plugin/plugin.json")).read_text())
            self.assertEqual(meta["version"], VERSION)
            if host == "claude":
                self.assertEqual(record["version"], meta["version"])
            self.assertIn("hybrid search", meta["description"])
            skill = (plugin / "skills/context/SKILL.md").read_text()
            self.assertIn("hybrid search by default", skill)
            self.assertIn("Automatic reads and temporary grants stay literal", skill)
        entry = bundle / "Connectors/plugins/personos-local/personos.py"
        self.mcp([PYTHON, "-IB", str(entry), "mcp"], self.home)
        self.assertFalse((bundle / "AgentPlugins/tests").exists())

    @unittest.skipUnless(shutil.which("codex"), "Codex CLI unavailable")
    def test_codex_no_duplicate_entries_or_silent_migration(self):
        shutil.copytree(ROOT, self.home / "AgentPlugins")
        config = self.home / ".codex/config.toml"
        config.parent.mkdir()
        for table in ["personos-context@personos-context-dev", "personos-local@personos-mac", "personos-plugin@personal"]:
            original = f"[plugins.'{table}']\nenabled = true\n"
            config.write_text(original)
            self.plugin("codex", "install", "conflict")
            self.assertEqual(config.read_text(), original)
        original = '[mcp_servers.personos_local]\ncommand = "python3"\nargs = ["personos.py", "mcp"]\n'
        config.write_text(original)
        self.plugin("codex", "install", "conflict")
        self.assertEqual(config.read_text(), original)
        config.write_text("[plugins.'personos-context@personos-context-dev']\nenabled = false\n")
        self.plugin("codex")
        self.assertIn("enabled = false", config.read_text())
        cache = config.parent / "plugins/cache/personos-local/personos-sync" / VERSION / "access.py"
        cache.write_text("# user modified")
        self.plugin("codex", "remove", "foreign")
        self.assertTrue(cache.exists())

    def start_agent(self):
        self.agent = self.start(COMMAND + ["a2a", "--port", "0"])
        self.url = urlsplit(get_line(self.agent.stderr).decode().strip())
        self.assertEqual(self.url.hostname, "127.0.0.1")

    def send(self, payload=None, **headers):
        conn = http.client.HTTPConnection(self.url.hostname, self.url.port, timeout=5)
        self.addCleanup(conn.close)
        if payload is None:
            conn.request("GET", self.url.path, headers=headers)
        else:
            defaults = {
                "A2A-Version": "1.0",
                "Authorization": f"Bearer {TOKEN}",
                "Content-Type": "application/json",
            }
            conn.request("POST", "/a2a", json.dumps(payload), {**defaults, **headers})
        return conn

    def test_agent_auth_and_boundaries(self):
        self.start_agent()
        card = json.loads(self.send().getresponse().read())
        self.assertEqual(card["version"], VERSION)
        self.assertIn("hybrid search by default", card["skills"][0]["description"])
        self.assertIn("manual approval", card["skills"][0]["description"])
        self.assertIn("蓝鲸展 开放时间", card["skills"][0]["examples"])
        self.assertEqual(card["supportedInterfaces"][0]["url"], f"http://{self.url.netloc}/a2a")
        self.assertNotIn(TOKEN, str(card))
        for headers, expected in (
            ({"Authorization": ""}, 401),
            ({"Authorization": "Bearer wrong"}, 401),
            ({"Origin": "http://example.invalid"}, 403),
            ({"Host": "evil.invalid"}, 403),
            ({"Sec-Fetch-Site": "cross-site"}, 403),
            ({"Content-Type": "text/plain"}, 415),
        ):
            response = self.send({}, **headers).getresponse()
            self.assertEqual(response.status, expected)
            self.assertIsNone(response.getheader("Access-Control-Allow-Origin"))
            response.read()
        for msg, headers, expected in (
            (rpc("SendMessage", 1), {"A2A-Version": ""}, -32009),
            (rpc("SendMessage", 1), {}, -32602),
            (rpc("GetTask", 1), {}, -32601),
        ):
            response = self.send(msg, **headers).getresponse()
            self.assertEqual(json.loads(response.read())["error"]["code"], expected)
        self.assertFalse(select.select([self.listener], [], [], 0)[0])

    def test_agent_message_and_cancellation(self):
        self.start_agent()
        msg = {"role": "ROLE_USER", "messageId": "test", "contextId": "ctx", "parts": [{"data": ARGUMENTS}]}
        conn = self.send(rpc("SendMessage", 7, message=msg))
        peer, request = self.accept()
        self.assertEqual(request, dict(client="A2A", **ARGUMENTS))
        peer.sendall(line(OK))
        reply = json.loads(conn.getresponse().read())["result"]["message"]
        self.assertEqual(reply["role"], "ROLE_AGENT")
        self.assertEqual(reply["contextId"], "ctx")
        self.assertEqual(reply["parts"][0]["data"], OK)
        msg["parts"] = [{"text": "差旅报销"}]
        conn = self.send(rpc("SendMessage", 8, message=msg))
        peer, request = self.accept()
        self.assertEqual(request["query"], "差旅报销")
        peer.sendall(line({"status": "denied", "items": [ITEM]}))
        denied = json.loads(conn.getresponse().read())["result"]["message"]["parts"][0]["data"]
        self.assertEqual(denied, {"status": "denied", "items": []})
        msg["parts"] = [{"text": "蓝鲸展"}]
        conn = self.send(rpc("SendMessage", 9, message=msg))
        peer, request = self.accept()
        self.assertEqual(request["query"], "蓝鲸展")
        conn.close()
        self.assertEqual(peer.recv(1), b"")


if __name__ == "__main__":
    unittest.main()
