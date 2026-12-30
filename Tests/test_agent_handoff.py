"""Exercise the optional helper using only disposable Git metadata, never a remote connection."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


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


if __name__ == "__main__":
    unittest.main()
