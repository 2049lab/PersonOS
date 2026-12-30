"""Use synthetic weights and mock transports, never the user's configured encoder."""

from __future__ import annotations

import hashlib
import json
import sys
import unittest
from contextlib import closing
from datetime import datetime, timezone
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))
sys.path.insert(1, str(Path(__file__).resolve().parents[1] / "Scripts/session_memory"))

from evidence_adapter import PassageSource
from local_embeddings import LocalEmbeddings, register_provider
from search_index import SharedIndex


class ConfiguredEmbeddings(unittest.TestCase):
    def setUp(self):
        directory = TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.home = Path(directory.name)
        self.runtime = self.home / "Runtime"
        (self.runtime / "models").mkdir(parents=True)
        (self.runtime / "llama").mkdir()
        self.weights = self.runtime / "models/forest.gguf"
        self.weights.write_bytes(b"GGUF synthetic")
        self.server = self.runtime / "llama/llama-server"
        self.server.write_bytes(b"test placeholder")
        self.server.chmod(0o700)
        self.profile = dict(version=1, provider="llama_cpp", model="models/forest.gguf",
                            sha256=self.digest(), dimensions=3, projection=2, pooling="mean",
                            query_template="Find {instruction}: {text}", document_template="Note: {text}")

    def digest(self):
        return hashlib.sha256(self.weights.read_bytes()).hexdigest()

    def configure(self, **profile):
        path = self.runtime / "embeddings.json"
        path.write_text(json.dumps(profile))
        path.chmod(0o600)
        return LocalEmbeddings(self.home)

    def test_default_and_explicit_text(self):
        default = LocalEmbeddings(self.home)
        self.assertEqual(default.dim, 512)
        self.assertFalse(default.installed)
        model = self.configure(version=1, provider="none")
        self.assertFalse(model.installed or model.warm())
        with self.assertRaises(RuntimeError):
            model.embed(["unused"])
        with closing(SharedIndex(self.home)) as shared:
            self.assertFalse(shared.acquire())
            self.assertFalse(shared.directory.exists())

    def test_prompt_pooling_projection_and_transport(self):
        model = self.configure(**self.profile)
        self.assertTrue(model.installed and model.verify())
        with patch.object(model, "_request", return_value=[{"index": 0, "embedding": [3, 4, 10]}]) as req:
            self.assertEqual(model.embed(["cedar"]), [[0.6, 0.8]])
            req.assert_called_once_with(["Note: cedar"])
            model.embed(["pine"], query=True, instruct="trees")
            req.assert_called_with(["Find trees: pine"])
        with patch.object(model, "_request", return_value=[{"index": 0, "embedding": [3, 4]}]):
            self.assertRaises(ValueError, model.embed, ["elm"])
        with patch("subprocess.Popen", side_effect=OSError()) as spawn:
            self.assertFalse(model.warm())
            args = spawn.call_args.args[0]
            self.assertEqual((args[0], args[args.index("-m")+1]), (self.server, self.weights))
            self.assertIn("--offline", args)
            self.assertEqual(args[args.index("--pooling")+1], "mean")
            self.assertTrue(args[args.index("--host")+1].endswith(".sock"))

    def test_plain_vectors_and_private_configuration(self):
        options = {k: self.profile[k] for k in ("provider", "version", "sha256", "dimensions", "model")}
        model = self.configure(**options)
        with patch.object(model, "_request", return_value=[dict(index=0, embedding=[4, 3, 0])]) as request:
            self.assertEqual(model.embed(["fern"], query=True, instruct="ignored"), [[0.8, 0.6, 0.0]])
            request.assert_called_once_with(["fern"])
        path = self.runtime / "embeddings.json"
        for payload in ("{", "{}", '{"version":1,"provider":"none","provider":"none"}'):
            path.write_text(payload)
            self.assertTrue(LocalEmbeddings(self.home).configuration_error)
        self.configure(**options)
        path.chmod(0o666)
        self.assertTrue(LocalEmbeddings(self.home).configuration_error)
        path.unlink()
        path.symlink_to(self.weights)
        self.assertTrue(LocalEmbeddings(self.home).configuration_error)

    def test_calibration_changes_selection_without_reindexing(self):
        baseline = self.configure(**self.profile)
        self.assertEqual((baseline.minimum, baseline.margin), (0.56, 0.05))
        tuned = self.configure(**self.profile, minimum=0.38, margin=0.12)
        self.assertEqual((tuned.minimum, tuned.margin), (0.38, 0.12))
        self.assertEqual(tuned.model_id, baseline.model_id)
        for option in ("minimum", "margin"):
            for value in (True, -0.01, 1.01, "0.5", float("inf"), float("nan"), None):
                invalid = self.configure(**(self.profile | {option: value}))
                self.assertTrue(invalid.configuration_error)

    def test_new_space_for_weight_or_semantic_changes(self):
        model = self.configure(**self.profile)
        for change in [dict(pooling="cls"), dict(dimensions=4), dict(projection=3),
                       dict(query_template="{text}"), dict(document_template="{text}")]:
            self.assertNotEqual(self.configure(**(self.profile | change)).model_id, model.model_id)
        self.assertFalse(model.installed)
        model = self.configure(**self.profile)
        self.assertTrue(model.verify())
        self.weights.write_bytes(b"GGUF different")
        self.assertFalse(model.installed)
        with patch("subprocess.Popen") as spawn:
            self.assertFalse(self.configure(**self.profile).warm())
            spawn.assert_not_called()
        new = self.configure(**(self.profile | dict(sha256=self.digest())))
        self.assertTrue(new.verify())
        self.assertNotEqual(model.model_id, new.model_id)

    def test_invalid_profiles_never_dispatch_an_executable_or_import(self):
        for change in [dict(provider="sys.exit"), dict(version=True), dict(server="/bin/sh"),
                       dict(model="../escape.gguf"), dict(model="/absolute.gguf"), dict(model="http://a"),
                       dict(query_template="{text.__class__}"), dict(document_template="{instruction}"),
                       dict(dimensions=True), dict(projection=100), dict(pooling="--help"), dict(sha256="")]:
            with self.subTest(change=change), patch("subprocess.Popen") as launch:
                model = self.configure(**(self.profile | change))
                self.assertFalse(model.installed or model.warm())
                self.assertTrue(model.configuration_error)
                launch.assert_not_called()
        alias = self.weights.with_name("alias.gguf")
        alias.symlink_to(self.weights)
        self.assertFalse(self.configure(**(self.profile | dict(model="models/alias.gguf"))).installed)

    def test_disable_keeps_only_authorized_vectors_and_changed_space_never_reads_them(self):
        self.configure(**self.profile)
        scope = {"a": "1", "b": "1"}

        def encode(texts):
            return [{"index": i, "embedding": [3, 4, 0]} for i, _ in enumerate(texts)]

        with closing(SharedIndex(self.home)) as writer:
            self.assertTrue(writer.acquire())
            source = PassageSource(datetime(2026, 1, 1, tzinfo=timezone.utc), ("spruce",))
            writer.memory.prepare(scope, dict.fromkeys(scope, 1), lambda _: source)
            with patch.object(writer.embedder, "_request", side_effect=encode):
                writer.memory.sync_vectors(scope, lambda keys: [dict(item=k, version=1, chunks=["spruce"])
                                                               for k in keys], reconcile=lambda: None)
            self.assertEqual(writer.ready, scope)
        self.configure(version=1, provider="none")
        with closing(SharedIndex(self.home)) as offline:
            self.assertTrue(offline.acquire())
            self.assertFalse(offline.memory.warm())
            self.assertEqual(offline.ready, scope)
            offline.memory.prune({"a": "1"}, reconcile=lambda: None)
            self.assertEqual(offline.ready, {"a": "1"})
        self.configure(**self.profile)
        with closing(SharedIndex(self.home)) as reader:
            self.assertTrue(reader.acquire(existing_only=True))
            self.assertEqual(reader.ready, {"a": "1"})
        self.configure(**(self.profile | dict(pooling="last")))
        with closing(SharedIndex(self.home)) as reader:
            with self.assertRaises(ValueError):
                reader.acquire(existing_only=True)
        with closing(SharedIndex(self.home)) as writer:
            self.assertTrue(writer.acquire())
            self.assertEqual(writer.ready, {})

    def test_registry_only_accepts_explicit_code_factories(self):
        factory = Mock(return_value=Mock(installed=True, dim=3, model_id="test"))
        register_provider("test_encoder", factory)
        with self.assertRaises(ValueError):
            register_provider("test_encoder", factory)
        self.assertIs(self.configure(version=1, provider="test_encoder", setting="local"), factory.return_value)
        factory.assert_called_once_with(self.home, {"setting": "local"})


if __name__ == "__main__":
    unittest.main()
