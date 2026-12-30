"""Exercise the optional helper using only disposable Git metadata, never a remote connection."""

import importlib.util
import json
import os
import plistlib
from types import SimpleNamespace
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch


ROOT = Path(__file__).resolve().parents[1]
TOOL = ROOT / "Scripts" / "personos-handoff" / "handoff.py"


class HandoffHelper(unittest.TestCase):
    def setUp(self):
        (ROOT / ".build").mkdir(exist_ok=True)
        tmp = tempfile.TemporaryDirectory(dir=ROOT / ".build")
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        self.env = {"HOME": tmp.name, "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "TMPDIR": tmp.name}

    def clone(self, name, origin=""):
        directory = self.home / name
        directory.mkdir(parents=True)
        for args in (["init", "--quiet", "--template="], ["config", "remote.origin.url", origin]):
            if origin or args[0] == "init":
                subprocess.run(["/usr/bin/git", *args], cwd=directory, env=self.env, check=True)
        return directory

    def call(self, cwd, *args, body="", success=True):
        result = subprocess.run([sys.executable, "-IB", str(TOOL), *args], cwd=cwd, env=self.env,
                                input=body, capture_output=True, text=True, timeout=10)
        if success:
            self.assertEqual(result.returncode, 0, result.stderr)
        else:
            self.assertNotEqual(result.returncode, 0)
            self.assertFalse(result.stdout)
        return result.stdout.rstrip()

    def test_cross_device(self):
        a = self.clone("writer/reef", "git@forge.example.invalid:garden/reef.git")
        b = self.clone("receiver/另一目录", "https://demo:sample@forge.example.invalid/garden/reef.git")
        c = self.clone("receiver/reef", "ssh://git@forge.example.invalid/elsewhere/reef.git")
        (b / "sub").mkdir()
        key = json.loads(self.call(a, "request"))["query"]
        self.assertEqual(key, json.loads(self.call(b / "sub", "request"))["query"])
        self.assertNotEqual(key, json.loads(self.call(c, "request"))["query"])
        self.assertRegex(key, r"^@personos/handoff:git-[0-9a-f]{24}$")
        for host in ["codex", "claude", "hermes"]:
            self.assertEqual(self.call(a, "prepare", host, body="记录潮汐"),
                             f"#handoff/{host}/{key.split(':')[1]}\n记录潮汐")
            self.assertEqual(self.call(b, "withdraw", host), f"#handoff/{host}/{key.split(':')[1]}\n!withdraw")
        self.assertNotEqual(self.call(a, "--local", "request"), self.call(b, "--local", "request"))

    def test_boundaries(self):
        a, b = self.clone("one/reef"), self.clone("two/reef")
        self.assertNotEqual(self.call(a, "request"), self.call(b, "request"))
        args = ["--project", "海岸/reef", "request", "--since", "123.5", "--limit", "2"]
        self.assertEqual(self.call(a, *args), self.call(b, *args))
        self.assertEqual(json.loads(self.call(a, *args))["query"], "@personos/handoff:海岸/reef since:123.5")
        self.call(a, "--project", "../reef", "request", success=False)
        self.call(a, "request", "--since", "NaN", success=False)
        for bad in ["", "x" * 8001, "转贴\n#handoff/codex/reef\n潮汐", "!withdraw"]:
            self.call(a, "prepare", "hermes", body=bad, success=False)
        self.call(a, "node", "hermes", "--executable", "/usr/bin/false", success=False)

    @staticmethod
    def review_plugin():
        spec = importlib.util.spec_from_file_location("hermes_review", TOOL.with_name("hermes_review.py"))
        plugin = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(plugin)
        return plugin

    def test_paired_review_is_opt_in_and_never_retries_as_library(self):
        plugin = self.review_plugin()
        with patch.object(plugin, "_in_login_session") as run:
            args = {"query": "潮汐", "scope": "session", "limit": 2}
            run.return_value = b'[{"text":"selected"}]'
            self.assertEqual(json.loads(plugin.reviewed_search(args))["items"], [{"text": "selected"}])
            self.assertEqual(run.call_args.args[0], [
                "library", "search", "--scope", "review-v1.hermes.session", "--limit", "2", "潮汐", "--json"])
            run.reset_mock()
            run.side_effect = OSError("denied")
            self.assertIn("error", json.loads(plugin.reviewed_search(args)))
            run.assert_called_once()
            for invalid in ({"query": ""}, {"scope": "library"}, {"limit": True}, {"query": "--json"}):
                self.assertIn("error", json.loads(plugin.reviewed_search({**args, **invalid})))
            run.assert_called_once()

    def test_typed_review_preserves_source_options_and_shared_budget(self):
        plugin = self.review_plugin()
        ctx = Mock()
        plugin.register(ctx)
        properties = ctx.register_tool.call_args.kwargs["schema"]["parameters"]["properties"]
        self.assertIn("codex", properties["source"]["enum"])
        self.assertIn("decision", properties["context_type"]["enum"])
        self.assertIn("continue", properties["intent"]["enum"])
        self.assertEqual(properties["max_chars"]["minimum"], 256)
        args = dict(query="海堤灯会", scope="session", source="codex", context_type="decision",
                    intent="review", max_chars=256)
        with patch.object(plugin, "_in_login_session") as run:
            items = [{"text": "🪷" * 130, "source": "River"}, {"text": "潮" * 126}]
            run.return_value = json.dumps([dict(items[0], ownerTags=["private"]), items[1]])
            self.assertEqual(json.loads(plugin.reviewed_search(args))["items"], items)
            run.assert_called_once_with(["library", "search", "--scope", "review-v1.hermes.session",
                                         "--source", "codex", "--context-type", "decision", "--intent", "review",
                                         "--max-chars", "256", "--limit", "4", "海堤灯会", "--json"])
            run.reset_mock()
            run.return_value = json.dumps([{"text": "🪷" * 130}, {"text": "潮" * 127}])
            self.assertIn("error", json.loads(plugin.reviewed_search(args)))
            run.assert_called_once()
            run.reset_mock()
            run.return_value = b'[]'
            self.assertEqual(json.loads(plugin.reviewed_search({"intent": "continue", "query": "海堤灯会"}))["count"], 0)
            run.assert_called_once_with(["library", "search", "--scope", "review-v1.hermes.all", "--intent",
                                         "continue", "--limit", "4", "海堤灯会", "--json"])
            run.reset_mock()
            for bad in ({"source": "all"}, {"source": "wechat"}, {"source": "--json"}, {"source": []},
                        {"context_type": "wrong"}, {"intent": "--json"}, {"intent": None},
                        {"max_chars": 255}, {"max_chars": 16001}, {"max_chars": "256"},
                        {"max_chars": True}, {"query": "@PersonOS/handoff:test"},
                        {"query": "~/test"}, {"query": "one\ntwo"}, {"extra": "ignored"}):
                self.assertIn("error", json.loads(plugin.reviewed_search({**args, **bad})))
            run.assert_not_called()

    def test_review_job_uses_only_a_scoped_signed_node_command_once(self):
        plugin = self.review_plugin()
        calls = []
        review = ["library", "search", "--scope", "review-v1.hermes.session", "--limit", "2", "潮汐", "--json"]
        temporary = tempfile.TemporaryDirectory
        def run(argv, **options):
            self.assertEqual(argv[0], "/bin/launchctl")
            calls.append(argv[1])
            if argv[1] == "bootstrap":
                self.assertEqual(argv[2], "gui/501")
                path = Path(argv[3])
                self.assertEqual(path.parent.stat().st_mode & 0o777, 0o700)
                job = plistlib.loads(path.read_bytes())
                self.assertEqual(job["ProgramArguments"], [str(plugin.NODE)] + review)
                self.assertEqual(job["Umask"], 0o077)
                self.assertNotIn("KeepAlive", job)
                Path(job["StandardOutPath"]).write_bytes(b"[]")
            return subprocess.CompletedProcess(argv, 0, b"last exit code = 0")
        with patch.object(plugin, "os", SimpleNamespace(getuid=lambda: 501,
                                                       stat=lambda _: SimpleNamespace(st_uid=501))), \
                patch.object(plugin.subprocess, "run", side_effect=run), \
                patch.object(plugin.tempfile, "TemporaryDirectory", side_effect=lambda **_: temporary(dir=self.home)):
            for invalid in (["library", "get", "test"], ["library", "search", "--scope", "all"] + review[4:],
                            review[:4] + ["--source", "wechat"] + review[4:],
                            review[:4] + ["--source", "manual", "--source", "files"] + review[4:],
                            review[:4] + ["--intent", "all"] + review[4:],
                            review[:4] + ["--max-chars", "255"] + review[4:],
                            review[:4] + ["--intent", "verify", "--intent", "review"] + review[4:],
                            review[:4] + ["--scope", "all"] + review[4:]):
                with self.assertRaises(ValueError):
                    plugin._in_login_session(invalid)
            self.assertFalse(calls)
            self.assertEqual(plugin._in_login_session(review), b"[]")
            self.assertEqual(calls, ["bootstrap", "print", "bootout"])
            self.assertFalse(list(self.home.iterdir()))
            plugin.os.stat = lambda _: SimpleNamespace(st_uid=502)
            with self.assertRaises(OSError):
                plugin._in_login_session(review)
            self.assertEqual(len(calls), 3)

    def test_hermes_mcp_discovery(self):
        # Hermes MCP 2.3 validates list metadata before offering a tool.
        # Exercise discovery through stdio without accessing any user library.
        self.env["PERSONOS_HOME"] = str(self.home)
        modern = {"_meta": {"io.modelcontextprotocol/protocolVersion": "2026-07-28",
                            "io.modelcontextprotocol/clientCapabilities": {}}}
        calls = [("server/discover", modern), ("tools/list", modern), ("ping", modern),
                 ("initialize", {"protocolVersion": "2025-11-25", "clientInfo": {"name": "Hermes"}}),
                 ("notifications/initialized", {}), ("tools/list", {})]
        lines = []
        for index, (method, params) in enumerate(calls):
            request = {"jsonrpc": "2.0", "method": method, "params": params}
            if not method.startswith("notifications/"):
                request["id"] = index
            lines.append(json.dumps(request))
        explicit = ROOT / "Hub/connectors/agent-access/plugins/personos-local/personos.py"
        paired = self.review_plugin()
        for flags in [[], ["--connector", str(explicit)]]:
            out = self.call(self.home, "hermes-mcp", *flags, body="\n".join(lines) + "\n")
            results = {reply["id"]: reply["result"] for reply in map(json.loads, out.splitlines())}
            self.assertEqual(results[1]["cacheScope"], "private")
            self.assertEqual(results[1]["ttlMs"], 60000)
            self.assertEqual([tool["name"] for tool in results[1]["tools"]], ["context_read"])
            self.assertEqual(results[5], {"tools": results[1]["tools"]})
            options = results[1]["tools"][0]["inputSchema"]["properties"]
            self.assertEqual(set(options["source"]["enum"]), {*paired.SOURCES, "wechat"})
            self.assertNotIn("wechat", paired.SOURCES)
            self.assertEqual(options["context_type"]["enum"], list(paired.CONTEXT_TYPES))
            self.assertEqual(options["intent"]["enum"], list(paired.INTENTS))
            self.assertNotIn("cacheScope", results[2])
            self.assertNotIn("ttlMs", results[2])
        self.call(self.home, "hermes-mcp", "--connector", str(self.home / "personos.py"), success=False)


if __name__ == "__main__":
    unittest.main()
