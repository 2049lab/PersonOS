"""Exercise model selection with isolated homes, synthetic credentials and no network."""

from __future__ import annotations

import hashlib
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "Scripts/session_memory"), str(ROOT / "Mac/Kristal")]
import maas
import model_config


class ModelConfig(unittest.TestCase):
    url = "https://model.example.test/v1/chat/completions"
    key = "fictional-key"

    def setUp(self):
        home = tempfile.TemporaryDirectory()
        self.addCleanup(home.cleanup)
        self.home = Path(home.name)
        self.enterContext(patch.dict(os.environ, {"HOME": str(self.home)}, clear=True))
        self.default = self.home / ".config/personos/model.json"
        self.legacy = self.home / ".config/maas/config.json"
        self.route = self.home / "route.json"
        self.previous = self.home / "previous.json"
        self.enterContext(patch.object(maas, "ROUTE", self.route))

    def write(self, path, url=None):
        path.parent.mkdir(exist_ok=True, parents=True)
        path.write_text(json.dumps({"chat_url": url or self.url, "api_key": self.key}))
        path.chmod(0o600)

    def test_default_and_explicit_config_stay_bound_without_environment(self):
        self.write(self.legacy)
        with self.assertRaises(FileNotFoundError):
            maas.bind("fictional", self.previous)
        self.write(self.default)
        maas.bind("fictional", self.previous)
        self.assertEqual(maas.private(self.route)["config"], str(self.default))
        self.assertNotIn(self.key, self.route.read_text())
        self.route.rename(self.previous)
        custom = self.home / "private override.json"
        self.write(custom)
        with patch.dict(os.environ, PERSONOS_MODEL_CONFIG=str(custom)):
            maas.bind("fictional", self.previous)
            self.assertEqual(model_config.config_path(), custom)
        self.assertTrue(maas.available())
        self.assertEqual(maas.version(), "fictional/" + hashlib.sha256(self.url.encode()).hexdigest())
        custom.unlink()
        self.assertFalse(maas.available())
        self.route.replace(self.previous)
        with self.assertRaises(FileNotFoundError):
            maas.bind("fictional", self.previous)

    def test_old_binding_and_explicit_migration_keep_endpoint_pin(self):
        self.write(self.legacy)
        self.route.write_text(json.dumps(dict(model="fictional", endpoint=hashlib.sha256(self.url.encode()).hexdigest())))
        self.route.chmod(0o600)
        self.assertTrue(maas.available())
        self.route.rename(self.previous)
        maas.bind("fictional", self.previous)
        self.assertEqual(maas.private(self.route)["config"], str(self.legacy))
        self.route.replace(self.previous)
        self.write(self.default, "https://other.example.test/v1/chat/completions")
        with patch.dict(os.environ, PERSONOS_MODEL_CONFIG=str(self.default)), self.assertRaises(PermissionError):
            maas.bind("fictional", self.previous)
        self.assertFalse(self.route.exists())

    def test_no_insecure_or_unpinned_config(self):
        for url in ("http://example.test/chat/completions", "https://@example.test/chat/completions",
                    self.url + "?query", self.url + "#fragment", self.url + "/extra"):
            self.write(self.default, url)
            with self.subTest(url=url), self.assertRaises(PermissionError):
                maas.bind("fictional", self.previous)
        self.write(self.default)
        self.default.chmod(0o640)
        with self.assertRaises(PermissionError):
            maas.bind("fictional", self.previous)
        self.default.chmod(0o600)
        with patch.object(os, "getuid", return_value=os.getuid() + 1), self.assertRaises(PermissionError):
            maas.bind("fictional", self.previous)
        link = self.home / "link.json"
        link.symlink_to(self.default)
        with patch.dict(os.environ, PERSONOS_MODEL_CONFIG=str(link)), self.assertRaises(PermissionError):
            maas.bind("fictional", self.previous)
        with patch.dict(os.environ, PERSONOS_MODEL_CONFIG="relative.json"), self.assertRaises(ValueError):
            maas.bind("fictional", self.previous)

    def test_session_request_and_revoked_file_stop(self):
        self.write(self.default)
        maas.bind("fictional", self.previous)
        http = Mock()
        client = http.Client.return_value
        client.post.return_value.status_code = 200
        client.post.return_value.json.return_value = dict(
            model="fictional", choices=[dict(finish_reason="stop", message=dict(content="{}"))]
        )
        with (
            patch.dict(sys.modules, httpx=http),
            patch.object(maas, "admit", return_value=True),
            maas.Batch(self.home) as batch,
        ):
            self.assertEqual(batch.generate("a", 1, "test", lambda: True), "{}")
            self.assertFalse(http.Client.call_args.kwargs["trust_env"])
            self.assertFalse(http.Client.call_args.kwargs["follow_redirects"])
            self.assertEqual(client.post.call_args.kwargs["headers"], {"Authorization": "Bearer " + self.key})
            self.assertNotIn("thinking", client.post.call_args.kwargs["json"])
            self.default.chmod(0o644)
            batch.ready = 0
            with self.assertRaises(maas.Unavailable):
                batch.generate("b", 1, "test", lambda: True)
            client.post.assert_called_once()

    def test_snapshot_compatibility_and_pinning(self):
        http = Mock()
        with patch.dict(sys.modules, httpx=http, timem=SimpleNamespace(Model=SimpleNamespace)):
            sys.modules.pop("memory_transport", None)
            from memory_transport import Transport

            endpoint = hashlib.sha256(self.url.encode()).hexdigest()
            self.write(self.legacy)
            self.assertEqual(model_config.snapshot_path(), self.legacy)
            Transport(self.legacy, endpoint, "fictional", self.home / "pace")
            self.assertEqual(http.Client.call_args.kwargs["headers"], {"api-key": self.key})
            self.write(self.default)
            self.assertEqual(model_config.snapshot_path(), self.default)
            Transport(self.default, endpoint, "fictional", self.home / "pace")
            self.assertEqual(http.Client.call_args.kwargs["headers"], {"Authorization": "Bearer " + self.key})
            with self.assertRaises(PermissionError):
                Transport(self.default, "unapproved", "fictional", self.home / "pace")
            missing = self.home / "missing.json"
            with patch.dict(os.environ, PERSONOS_MODEL_CONFIG=str(missing)):
                self.assertEqual(model_config.snapshot_path(), missing)

    def test_standalone_install_with_isolated_python(self):
        self.write(self.default)
        scripts = self.home / "Scripts/session_memory"
        lib = self.home / "Mac/Kristal"
        for folder, module in ((scripts, maas), (lib, model_config)):
            folder.mkdir(parents=True)
            (folder / Path(module.__file__).name).write_bytes(Path(module.__file__).read_bytes())
        subprocess.run([sys.executable, "-IB", scripts / "maas.py", "fictional", self.previous],
                       check=True, timeout=10)
        route = maas.private(scripts / "route.json")
        self.assertEqual(route["config"], str(self.default))
        self.assertNotIn(self.key, json.dumps(route))


if __name__ == "__main__":
    unittest.main()
