"""Stage distribution resources and exercise installer decisions without network or launchd."""

from __future__ import annotations

import hashlib
import json
import subprocess
import sys
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory


ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "Mac/Kristal"


class EmbeddingPackaging(unittest.TestCase):
    def setUp(self):
        temporary = TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.home = Path(temporary.name)
        self.runtime = self.home / "Library/Application Support/PersonOS/Runtime"
        self.runtime.mkdir(parents=True, mode=0o700)
        self.config = self.runtime / "embeddings.json"
        self.lib = self.home / "Resources/Kristal"
        tools = self.home / "bin"
        tools.mkdir()
        self.env = dict(HOME=str(self.home), PATH=f"{tools}:/usr/bin:/bin", TMPDIR=str(self.home))
        for command in ("curl", "tar", "launchctl"):
            stub = tools / command
            stub.write_text('#!/bin/sh\ntouch "$HOME/unexpected"\nexit 99\n')
            stub.chmod(0o700)
        unsupported = tools / "uname"
        unsupported.write_text("#!/bin/sh\necho synthetic\n")
        unsupported.chmod(0o700)
        (tools / "python3.11").symlink_to(sys.executable)

    def configure(self, **profile):
        self.config.write_text(json.dumps(dict(version=1, **profile)))
        self.config.chmod(0o600)

    def check_install(self, *args, ok=True):
        result = subprocess.run(["/bin/bash", ROOT / "Scripts/install-embeddings.sh", *args],
                                cwd=self.home, env=self.env, text=True, capture_output=True, timeout=10)
        self.assertFalse((self.home / "unexpected").exists(), "An opaque artifact was executed or requested")
        self.assertFalse((self.runtime / "qwen3-embedding-0.6b-q8-b13800/model.gguf").exists())
        self.assertEqual(result.returncode == 0, ok, result.stderr)
        return result

    def test_packaged_custom_profile_checks_weights_without_running_server(self):
        subprocess.run(["/bin/bash", ROOT / "Scripts/prepare-library.sh", self.lib],
                       cwd=self.home, env=self.env, check=True)
        for path in [SOURCE / "local_embeddings.py", SOURCE / "embeddings.example.json",
                     SOURCE / "embedding_providers/__init__.py", *(SOURCE / "embedding_providers").glob("*.py")]:
            self.assertEqual((self.lib / path.relative_to(SOURCE)).read_bytes(), path.read_bytes())
        self.assertFalse((self.lib / "embeddings.json").exists())
        profile = json.loads((self.lib / "embeddings.example.json").read_text())
        weights = self.runtime / profile["model"]
        weights.parent.mkdir(parents=True)
        weights.write_bytes(b"fictional model")
        profile["sha256"] = hashlib.sha256(weights.read_bytes()).hexdigest()
        self.config.write_text(json.dumps(profile))
        self.config.chmod(0o600)
        self.check_install(sys.executable, self.lib, ok=False)
        server = self.runtime / "llama/llama-server"
        server.parent.mkdir()
        server.write_text('#!/bin/sh\ntouch "$HOME/unexpected"\nexit 99\n')
        server.chmod(0o700)
        self.check_install(sys.executable, self.lib)
        legacy = self.runtime / "qwen3-embedding-0.6b-q8-b13800/llama/llama-server"
        legacy.parent.mkdir(parents=True)
        server.rename(legacy)
        self.check_install(sys.executable, self.lib)
        weights.write_bytes(b"replaced")
        self.check_install(sys.executable, self.lib, ok=False)

    def test_explicit_text_works_before_platform_or_download_checks(self):
        self.configure(provider="none")
        self.check_install()
        self.assertEqual(list(self.runtime.iterdir()), [self.config])

    def test_only_an_absent_profile_reaches_default_platform_check(self):
        self.assertIn("Apple silicon", self.check_install(ok=False).stderr)
        self.configure(provider="unknown")
        self.assertNotIn("Apple silicon", self.check_install(ok=False).stderr)
        self.config.unlink()
        self.config.symlink_to("missing")
        self.assertNotIn("Apple silicon", self.check_install(ok=False).stderr)


if __name__ == "__main__":
    unittest.main()
