"""The shipped Hub must treat catalogs and local packages as untrusted data."""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]


class MarketTest(unittest.TestCase):
    def setUp(self):
        self.base = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.worker = self.base / "hub.py"
        self.store = self.base / "store"
        self.repo = self.base / "local hub"
        self.repo.mkdir()
        for name, output in [("Mac/Kristal/hub.py", "hub.py"), ("Hub/scripts/catalog.py", "hub_catalog.py"),
                             ("Hub/index.json", "hub-index.json"), ("Mac/Kristal/sync_defaults.json", "sync_defaults.json")]:
            shutil.copyfile(ROOT / name, self.base / output)
        with patch.dict(sys.modules), patch.object(sys, "path", [str(self.base), *sys.path]):
            import hub
            self.hub = hub
        self.package = json.loads((ROOT / "Hub/connectors/mail-exports/connector.json").read_bytes())
        self.package.update(id="sample", name="Example")
        self.publish()

    def publish(self):
        row = dict(self.package, manifest=f"connectors/{self.package['id']}/connector.json")
        (self.repo / "index.json").write_text(json.dumps(dict(format=1, connectors=[row], support=[])))

    def call(self, op, entry=None, ok=True, **args):
        if entry:
            args.update(id=entry["id"], digest=entry["digest"])
        content = subprocess.check_output([sys.executable, "-IB", self.worker, self.store],
                                          input=json.dumps(dict(op=op, **args)).encode(), timeout=10)
        result = json.loads(content)
        self.assertEqual(not result["issue"], ok, result)
        return result

    @staticmethod
    def find(result, slug):
        return next(item for item in result["entries"] if item["package"]["id"] == slug)

    def test_default_local_updates_and_offline_retention(self):
        public = self.call("list")
        self.assertEqual(len(public["sources"]), 1)
        self.assertTrue(public["sources"][0]["isDefault"])
        self.assertTrue(self.find(public, "browser")["bundled"])
        self.assertFalse(any(a["package"]["id"] == "cloud-apps" for a in public["entries"]))
        self.assertEqual(self.call("forget", source=public["sources"][0]["id"]), public)
        added = self.call("add", address=str(self.repo))
        source = added["sources"][1]["id"]
        item = self.find(added, "sample")
        self.assertTrue(item["canInstall"])
        result = self.call("install", item)
        self.assertTrue(self.find(result, "sample")["installed"])
        self.package.update(version="0.2.0")
        self.publish()
        # Recreate the same local source without a network refresh.
        result = self.call("forget", source=source)
        self.assertTrue(self.find(result, "sample")["installed"])
        result = self.call("add", address=str(self.repo))
        newer = self.find(result, "sample")
        self.assertTrue(newer["updateAvailable"])
        self.assertEqual(newer["installedVersion"], "0.1.0")
        self.call("install", item, ok=False)
        result = self.call("install", newer)
        self.assertEqual(self.find(result, "sample")["installedVersion"], "0.2.0")
        self.call("forget", source=source)
        result = self.call("remove", newer)
        self.assertEqual(result, public)

    def test_previews_follow_the_selected_manifest_and_installed_receipt(self):
        public = self.call("list")
        self.assertTrue(all(item["disclosure"] for item in public["entries"]))
        index = self.repo / "index.json"
        doc = json.loads(index.read_bytes())
        preview = dict(reads="Reading list", saves="Title and time", example="Garden design")
        doc["disclosures"] = {"sample": preview}
        index.write_text(json.dumps(doc))
        result = self.call("add", address=str(self.repo))
        item = self.find(result, "sample")
        self.assertEqual(item["disclosure"], preview)
        self.assertNotIn("disclosure", item["package"])
        self.call("install", item)
        result = self.call("forget", source=item["source"]["id"])
        self.assertEqual(self.find(result, "sample")["disclosure"], preview)
        for invalid in ({"gmail": preview}, {"sample": {"reads": "bad"}}, []):
            index.write_text(json.dumps(doc | {"disclosures": invalid}))
            self.call("add", address=str(self.repo), ok=False)

    def test_malformed_sources_and_packages_do_not_install(self):
        for address in ("http://example.org/repo", "https://a:b@example.org/repo",
                        "https://example.org/repo?token=sample", "-x", "file:///tmp"):
            self.call("add", address=address, ok=False)
        for invalid in ({"collection": ["on-demand"]}, {"runtime": {"type": "shell"}},
                        {"id": "../outside"}, {"permissions": ["network"]}):
            manifest = self.repo / "connector.json"
            manifest.write_text(json.dumps(self.package | invalid))
            self.call("preview", path=str(manifest), ok=False)
        self.assertFalse((self.store / "installed").exists())
        bad = self.repo / "payload.zip"
        with ZipFile(bad, "w") as archive:
            archive.writestr("connector.json", json.dumps(self.package))
            archive.writestr("../outside", b"never run")
        self.call("preview", path=str(bad), ok=False)
        self.assertFalse((self.repo.parent / "outside").exists())

    def test_preview_rechecks_content_and_respects_ownership(self):
        manifest = self.repo / "connector.json"
        manifest.write_text(json.dumps(self.package))
        path = str(self.repo)
        preview = self.call("preview", path=path)["preview"]
        manifest.write_text(json.dumps(dict(self.package, name="Changed")))
        self.call("install", preview, path=path, ok=False)
        self.assertFalse((self.store / "installed").exists())
        result = self.call("add", address=path)
        self.call("install", self.find(result, "sample"))
        self.call("preview", path=path, ok=False)

    def test_scheduled_workers_are_installable_but_never_execute_at_install(self):
        import hashlib
        runner = b"raise SystemExit('do not run this during installation')"
        entry = "connectors/sample/collect.py"
        target = self.repo / entry
        target.parent.mkdir(parents=True)
        target.write_bytes(runner)
        self.package.update(permissions=["local-client", "network"],
                            runtime={"type": "python-worker-v1", "files": {entry: hashlib.sha256(runner).hexdigest()}})
        self.publish()
        row = self.find(self.call("add", address=str(self.repo)), "sample")
        self.assertTrue(row["canInstall"])
        installed = self.find(self.call("install", row), "sample")
        self.assertTrue(installed["installed"])
        self.assertFalse(installed["active"])
        self.assertFalse(installed["bundled"])
        self.call("remove", installed)
        for path in ("shared/collect.py", "shared/nested/collect.py"):
            self.package["runtime"]["files"][path] = hashlib.sha256(runner).hexdigest()
            self.publish()
            market = self.hub.Market(self.store)
            with patch.object(self.hub, "request_public", return_value=(self.base / "hub-index.json").read_bytes()):
                market.run({"op": "refresh"})
            result = {"entries": list(market.listing())}
            self.assertTrue(market.feeds[1]["source"]["issue"] or not self.find(result, "sample")["canInstall"])
            del self.package["runtime"]["files"][path]

    def test_public_git_fallback_only_for_transport_errors(self):
        hub = self.hub
        official = hub.source(hub.PUBLIC)
        files = {"connectors/sample/collect.py": "unused"}
        with patch.object(hub, "request_public", side_effect=subprocess.CalledProcessError(28, "curl")), \
                patch.object(hub, "from_git", return_value={"verified": True}) as fetch:
            for wanted in (None, files):
                self.assertEqual(hub.remote(official, wanted), {"verified": True})
                fetch.assert_called_with(hub.PUBLIC, wanted)
        with patch.object(hub, "request_public", return_value=b"{}"), patch.object(hub, "from_git") as fetch:
            with self.assertRaises(hub.Issue):
                hub.remote(official)
            fetch.assert_not_called()

    def test_tampered_worker_is_never_activated(self):
        root = ROOT / "Hub/connectors/weflow"
        item = self.call("preview", path=str(root))["preview"]
        dest = self.base / "worker.zip"
        manifest = json.loads((root / "connector.json").read_bytes())
        with ZipFile(dest, "w") as archive:
            archive.writestr("connector.json", json.dumps(manifest))
            for file in manifest["runtime"]["files"]:
                archive.writestr(file, b"bad")
        self.call("install", item, path=str(dest), ok=False)
        self.assertFalse((self.store / "packages").exists())
        self.call("install", item, path=str(root))
        self.assertTrue((self.store / "packages/weflow" / item["digest"] / "wechat_sync.py").exists())
        self.call("remove", item)
        self.assertFalse((self.store / "packages/weflow").exists())
