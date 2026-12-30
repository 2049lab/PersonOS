"""Offline distribution fixtures. No external model, account or network."""
from __future__ import annotations

import hashlib
import io
import json
from pathlib import Path
import shutil
import sys
import tarfile
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from threading import Event
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Mac/Kristal"))
import local_embeddings as local


def checksum(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


class Performance(unittest.TestCase):
    def test_repeat_windows_use_one_request_and_preserve_order(self):
        model = local.LocalEmbeddings(Path("/uninstalled"))

        def request(texts):
            return [dict(index=i, embedding=[float(text == str(j)) for j in range(1024)])
                    for i, text in enumerate(texts)]

        source = [str(i % 8) for i in range(64)]
        with patch.object(model, "_request", side_effect=request) as transport:
            result = model.embed(source)
            self.assertEqual(transport.call_count, 1)
            self.assertEqual([v.index(1.) for v in result], list(range(8)) * 8)
            self.assertIsNot(result[0], result[8])
            self.assertEqual(model.embed([]), [])
            self.assertEqual(transport.call_count, 1)

    def test_unverified_executable_is_not_started(self):
        with tempfile.TemporaryDirectory() as root:
            model = local.LocalEmbeddings(Path(root))
            (model.root / "llama").mkdir(parents=True)
            (model.root / "model.gguf").write_bytes(b"fictional")
            (model.root / "llama/llama-server").write_bytes(b"untrusted")
            with patch.object(local.subprocess, "Popen", side_effect=AssertionError("Unexpected launch")):
                self.assertFalse(model.warm())

    def test_interactive_query_precedes_the_next_backfill_request(self):
        model = local.LocalEmbeddings(Path("/uninstalled"))
        first, release = Event(), Event()
        calls = []

        def request(texts):
            calls.append(texts[0])
            if len(calls) == 1:
                first.set()
                self.assertTrue(release.wait(3))
            return [dict(index=i, embedding=[1.] + [0.] * 1023) for i in range(len(texts))]

        with patch.object(model, "_request", side_effect=request), ThreadPoolExecutor(2) as executor:
            initial = executor.submit(model.embed, [str(i) for i in range(48)])
            try:
                self.assertTrue(first.wait(2))
                query = executor.submit(model.embed, ["boat"], query=True)
                with model._priority:
                    self.assertTrue(model._priority.wait_for(lambda: model._queries == 1, timeout=2))
            finally:
                release.set()
            self.assertEqual(len(initial.result(timeout=3)), 48)
            self.assertEqual(len(query.result(timeout=3)), 1)
        self.assertEqual(calls, ["0", "Query: boat", "16", "32"])


class Delivery(unittest.TestCase):
    def setUp(self):
        import embedding_install as install
        self.install = install
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.support = Path(tmp.name) / "support"
        self.support.mkdir(mode=0o700)
        self.source = Path(tmp.name) / "offline"
        self.source.mkdir()
        self.model = self.source / "model.gguf"
        self.model.write_bytes(b"fictional model")
        self.archive = self.source / "llama.tar.gz"
        self.package()
        for attr, value in (("MODEL_HASH", checksum(self.model)), ("SERVER_HASH", checksum(self.archive))):
            self.enterContext(patch.object(install, attr, value))
        self.enterContext(patch.object(install, "supported", return_value=True))
        self.fetch = self.enterContext(patch.object(install, "download", side_effect=AssertionError("No network")))
        self.probe = self.enterContext(patch.object(install, "probe", return_value=True))

    def package(self, extra=None):
        with tarfile.open(self.archive, mode="w:gz") as archive:
            for name in ("llama-server", "libtest.0.dylib", "other-tool", extra):
                if not name:
                    continue
                info = tarfile.TarInfo("dist/" + name)
                data = ("fixture " + name).encode()
                info.size, info.mode = len(data), 0o755
                archive.addfile(info, io.BytesIO(data))
            alias = tarfile.TarInfo("dist/libtest.dylib")
            alias.type, alias.linkname = tarfile.SYMTYPE, "libtest.0.dylib"
            archive.addfile(alias)

    def load(self):
        self.install.install(self.support, "import", self.source)
        return self.install.active(self.support)

    def test_absent_status_no_side_effects_then_offline_import(self):
        self.assertEqual(self.install.status(self.support)["state"], "missing")
        self.assertFalse(any(self.support.iterdir()))
        root = self.load()
        self.assertTrue(self.install.verify(root))
        self.assertEqual(self.install.status(self.support)["state"], "installed")
        self.assertFalse((root / "llama/other-tool").exists())
        alias = root / "llama/libtest.dylib"
        self.assertFalse(alias.is_symlink())
        self.assertEqual(alias.read_bytes(), b"fixture libtest.0.dylib")
        self.assertEqual(self.load(), root)
        self.fetch.assert_not_called()

    def test_no_network_or_execution_on_missing_or_incorrect_files(self):
        self.model.write_bytes(b"invalid")
        with self.assertRaises(ValueError):
            self.load()
        self.model.unlink()
        with self.assertRaises(OSError):
            self.load()
        self.assertEqual(self.install.status(self.support)["state"], "missing")
        self.fetch.assert_not_called()
        self.probe.assert_not_called()

    def test_archive_member_traversal_refused_even_for_fixture_pin(self):
        self.package("../outside.dylib")
        with patch.object(self.install, "SERVER_HASH", checksum(self.archive)), self.assertRaises(ValueError):
            self.load()
        self.probe.assert_not_called()

    def test_tamper_blocks_launch_and_offline_repair_is_atomic(self):
        old = self.load()
        (old / "llama/llama-server").chmod(0o700)
        (old / "llama/llama-server").write_bytes(b"replacement")
        self.assertFalse(self.install.verify(old))
        with patch.object(local.subprocess, "Popen", side_effect=AssertionError("Unexpected launch")):
            self.assertFalse(local.LocalEmbeddings(self.support).warm())
        self.probe.return_value = False
        with self.assertRaises(RuntimeError):
            self.install.install(self.support, "repair")
        self.assertEqual(self.install.active(self.support), old)
        self.probe.return_value = True
        self.install.install(self.support, "repair")
        new = self.install.active(self.support)
        self.assertNotEqual(new, old)
        self.assertTrue(self.install.verify(new))
        self.assertTrue(old.is_dir())
        self.fetch.assert_not_called()

    def test_symlink_and_injected_dylib_never_reach_an_encoder(self):
        root = self.load()
        extra = root / "llama/unexpected.dylib"
        extra.touch()
        self.assertFalse(self.install.verify(root))
        extra.unlink()
        model = root / "model.gguf"
        model.unlink()
        model.symlink_to(self.model)
        self.assertFalse(self.install.verify(root))

    def test_smoke_fixture_requires_a_private_copy_of_the_selected_slot(self):
        source = self.load()
        library = self.support.parent / "isolated"
        target = library / "Runtime" / self.install.RELEASE
        target.parent.mkdir(parents=True)
        target.symlink_to(source.parent)
        model = local.LocalEmbeddings(library)
        self.assertFalse(model.installed)
        target.unlink()
        shutil.copytree(source.parent, target, symlinks=True)
        self.assertTrue(model.installed)
        self.assertEqual(model.root, target / source.name)
        self.assertTrue(self.install.verify(model.root))
        (model.root / "model.gguf").unlink()
        self.assertFalse(model.installed)
        self.assertTrue(self.install.verify(source))

    def test_install_lock_and_index_status_are_separate(self):
        with self.install.install_lock(self.support):
            with self.assertRaises(BlockingIOError):
                self.load()
        self.load()
        directory = self.support / "KristalRetrieval"
        directory.mkdir(mode=0o700)
        self.install.report_index(directory, 7, 21)
        state = self.install.status(self.support)
        self.assertEqual((state["done"], state["total"]), (7, 21))
        self.assertEqual(state["index"], "pending")
        self.install.report_index(directory, 21, 21)
        self.assertEqual(self.install.status(self.support)["index"], "completed")
        self.assertNotIn("fixture", json.dumps(state))

    def test_explicit_import_can_recover_a_broken_selector_without_using_its_path(self):
        old = self.load()
        marker = old.parent / "active.json"
        marker.write_text('"../../wrong"')
        self.assertEqual(self.install.status(self.support)["state"], "incomplete")
        new = self.load()
        self.assertNotEqual(new, old)
        self.assertTrue(self.install.verify(new))
        self.fetch.assert_not_called()

    def test_legacy_files_remain_available_and_are_not_overwritten(self):
        base = self.support / "Runtime" / self.install.RELEASE
        folder = base / "llama"
        folder.mkdir(parents=True)
        (base / "model.gguf").write_bytes(self.model.read_bytes())
        (folder / "llama-server").write_bytes(b"legacy runtime")
        (folder / "llama-server").chmod(0o700)
        names = ("model.gguf", "llama/llama-server")
        (base / "SHA256SUMS").write_text("".join(f"{checksum(base / name)}  {name}\n" for name in names))
        self.assertEqual(self.install.active(self.support), base)
        self.assertTrue(self.install.status(self.support)["legacy"])
        self.assertTrue(self.install.verify(base))
        (folder / "llama-server").write_bytes(b"changed")
        self.assertFalse(self.install.verify(base))
        self.assertNotEqual(self.load(), base)
        self.assertEqual((folder / "llama-server").read_bytes(), b"changed")


if __name__ == "__main__":
    unittest.main()
