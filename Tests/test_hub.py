"""The shipped Hub must treat catalogs and local packages as untrusted data."""
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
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
            if op == "install" and entry.get("listingDigest"):
                args["listingDigest"] = entry["listingDigest"]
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
        ids = {row["package"]["id"] for row in public["entries"]}
        self.assertEqual(ids, self.hub.OFFICIAL_COLLECTORS)
        self.assertEqual(len(ids), 26)
        self.assertEqual(len(json.loads((self.base / "hub-index.json").read_bytes())["support"]), 3)
        self.assertEqual(len(self.hub.OFFICIAL_UNLISTED), 109)
        self.assertTrue({"apple-notes", "things", "apple-mail", "apple-contacts"} <= ids)
        self.assertFalse({"cloud-apps", "trello", "bear", "lichess", "mastodon"} & ids)
        self.assertFalse(any("network" in row["package"]["permissions"] for row in public["entries"]))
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

    def test_only_bundled_weflow_gets_the_reviewed_contributor(self):
        market = self.hub.Market(self.store)
        release = self.find(self.call("list"), "weflow")
        self.assertTrue(release["bundled"] and release["contributor"])
        self.assertEqual(release["contributor"], self.hub.BUNDLED_CONTRIBUTORS["weflow"])
        row, source = release["package"], release["source"]
        self.assertIsNone(market.entry(self.hub.LOCAL, row)["contributor"])
        self.assertIsNone(market.entry(source, dict(row, version="9.0.0"))["contributor"])
        self.assertIsNone(market.entry(source, row, unknown=True)["contributor"])

    def test_unlisted_official_packages_stay_manageable_but_cannot_be_reinstalled(self):
        for slug in ("task-feed", "trello", "bear", "lichess", "mastodon"):
            with self.subTest(slug=slug):
                self.check_unlisted_receipt(slug)

    def check_unlisted_receipt(self, slug):
        manifest = f"connectors/{slug}/connector.json"
        old = json.loads((ROOT / "Hub" / manifest).read_bytes())
        source = self.hub.source(self.hub.PUBLIC)
        stale = dict(id=f"{source['id']}/{slug}", digest=self.hub.manifest_digest(old))
        # Simulate both an older bundled catalog and a newer cached release.
        seed = self.base / "hub-index.json"
        seed.write_text(json.dumps(dict(format=1, connectors=[dict(old, manifest=manifest)])))
        newer = dict(old, version="9.0.0", manifest=manifest)
        self.assertEqual(self.refresh(dict(format=1, connectors=[newer]))["entries"], [])
        self.call("install", stale, ok=False)
        receipt = self.store / "installed" / f"{slug}.json"
        self.assertFalse(receipt.exists())

        grant = self.store / "grants" / (self.hub.sha(stale["id"].encode()) + ".json")
        self.hub.atomic(receipt, self.hub.encoded(dict(source=source, package=old, digest=stale["digest"])))
        self.hub.atomic(grant, b"legacy permission")
        saved = receipt.read_bytes()
        item, = self.call("list")["entries"]
        self.assertTrue(item["installed"] and item["unlisted"])
        self.assertEqual(item["package"], old)
        self.assertFalse(item["canInstall"] or item["updateAvailable"])
        self.call("install", item, ok=False)
        self.assertEqual(receipt.read_bytes(), saved)
        self.assertEqual(grant.read_bytes(), b"legacy permission")
        self.assertEqual(self.call("remove", item)["entries"], [])
        self.assertFalse(receipt.exists() or grant.exists())

    def test_retirement_is_limited_to_the_default_catalog(self):
        self.package["id"] = "monday"
        self.publish()
        added = self.call("add", address=str(self.repo))
        item = self.find(added, "monday")
        self.assertFalse(item["source"]["isDefault"] or item.get("unlisted"))
        self.assertTrue(self.find(self.call("install", item), "monday")["installed"])
        self.call("remove", item)

    def test_offline_editors_install_verified_payloads_without_starting_collectors(self):
        subprocess.run(["bash", "Scripts/prepare-market.sh", self.base], cwd=ROOT, check=True)
        market = self.hub.Market(self.store)
        with patch.object(self.hub, "remote", side_effect=AssertionError("unnecessary download")):
            for slug in ("cursor", "trae", "copilot"):
                item = self.find(self.call("list"), slug)
                self.assertTrue(item["canInstall"] and not item["bundled"])
                market.run(dict(op="install", id=item["id"], digest=item["digest"]))
                root = self.store / "packages" / slug / item["digest"]
                for path, digest in item["package"]["runtime"]["files"].items():
                    self.assertEqual(self.hub.sha((root / Path(path).name).read_bytes()), digest)
                self.assertTrue(self.find(self.call("list"), slug)["installed"])
                self.assertFalse((self.store / "grants").exists())

    def test_editor_archives_only_supply_the_exact_official_release(self):
        subprocess.run(["bash", "Scripts/prepare-market.sh", self.base], cwd=ROOT, check=True)
        market = self.hub.Market(self.store)
        item = self.find(self.call("list"), "cursor")
        row = item["package"]
        paths = row["runtime"]["files"]
        archive = self.base / "AgentPackages" / f"cursor-{row['version']}.zip"
        with patch.object(self.hub, "remote", return_value={}) as fetch:
            for other in (dict(item, source=self.hub.source(str(self.repo))),
                          dict(item, package=dict(row, name="Changed")),
                          dict(item, listing={"publisher": "Other"}), dict(item, publisherUnknown=True)):
                market.install_files(other, paths)
                fetch.assert_called_once_with(other["source"], paths)
                fetch.reset_mock()
            with ZipFile(archive) as source:
                original = {key: source.read(key) for key in source.namelist()}
            for changes in ({"connector.json": self.hub.encoded(dict(row, name="Changed"))},
                            {next(iter(paths)): b"changed"}):
                with ZipFile(archive, "w") as target:
                    for name, content in (original | changes).items():
                        target.writestr(name, content)
                with self.assertRaises(self.hub.Issue):
                    market.run(dict(op="install", id=item["id"], digest=item["digest"]))
                self.assertFalse((self.store / "installed").exists())
            fetch.assert_not_called()

    def test_unregistered_default_package_requires_a_valid_community_listing(self):
        doc = self.community_index()
        del doc["listings"]
        result = self.refresh(doc)
        self.assertNotIn("sample", {e["package"]["id"] for e in result["entries"]})
        source = self.hub.source(self.hub.PUBLIC)
        self.call("install", id=source["id"] + "/sample", digest=self.hub.manifest_digest(self.package), ok=False)
        self.assertTrue(self.find(self.refresh(self.community_index()), "sample")["canInstall"])

    def test_community_metadata_cannot_replace_or_restore_an_official_id(self):
        public = self.call("list")
        for slug in ("cursor", "task-feed", "trello", "bear", "lichess", "mastodon"):
            with self.subTest(slug=slug):
                self.package.update(id=slug, version="9.0.0")
                doc = self.community_index()
                self.assertEqual(self.refresh(doc)["entries"], public["entries"])

    def test_background_checks_only_catalogs_and_keeps_last_good_data(self):
        initial = self.call("add", address=str(self.repo))
        self.call("install", self.find(initial, "sample"))
        receipt = self.store / "installed/sample.json"
        installed = receipt.read_bytes()
        package = self.base / "standalone.zip"
        with ZipFile(package, "w") as archive:
            archive.writestr("connector.json", json.dumps(dict(self.package, id="standalone")))
        preview = self.call("preview", path=str(package))["preview"]
        self.call("install", preview, path=str(package))
        package.unlink()
        self.package.update(version="0.2.0")
        self.publish()
        request = {"op": "checkUpdates"}
        with patch.object(self.hub, "request_public", return_value=(self.base / "hub-index.json").read_bytes()), \
                patch.object(self.hub, "local", side_effect=AssertionError("reopened a local package")), \
                patch.object(self.hub, "verify", side_effect=AssertionError("tried to install")):
            result = self.hub.process(self.store, request)
            self.assertEqual(result, self.call("list"))
            self.assertTrue(self.find(result, "standalone")["isLocal"])
            self.assertFalse(self.find(result, "standalone")["updateAvailable"])
            self.assertTrue(self.find(result, "sample")["updateAvailable"])
            with patch.object(self.hub, "atomic", side_effect=AssertionError("rewrote identical cache")):
                self.assertEqual(self.hub.process(self.store, request), result)
            (self.repo / "index.json").write_bytes(b"{}")
            failed = self.hub.process(self.store, request)
            self.assertTrue(failed["sources"][1]["issue"])
            self.assertTrue(self.find(failed, "sample")["updateAvailable"])
            self.assertEqual(self.find(failed, "sample")["package"], self.find(result, "sample")["package"])
            self.publish()
            self.assertEqual(self.hub.process(self.store, request), result)
        self.assertEqual(receipt.read_bytes(), installed)

    def test_slow_check_does_not_block_or_undo_manual_changes(self):
        item = self.find(self.call("add", address=str(self.repo)), "sample")
        self.package.update(version="0.2.0")
        self.publish()
        fetched, release = threading.Event(), threading.Event()
        remote = self.hub.remote

        def wait_on_local(src, *args, **kwargs):
            if src["isDefault"]:
                return self.hub.catalog((self.base / "hub-index.json").read_bytes())
            rows = remote(src, *args, **kwargs)
            fetched.set()
            if not release.wait(20):
                raise TimeoutError
            return rows

        with patch.object(self.hub, "remote", side_effect=wait_on_local), ThreadPoolExecutor(1) as executor:
            pending = executor.submit(self.hub.process, self.store, {"op": "checkUpdates"})
            try:
                self.assertTrue(fetched.wait(3))
                self.call("install", item)
                self.call("forget", source=item["source"]["id"])
                self.package.update(version="0.1.0")
                self.publish()
                # Identical address and catalog but a new source, not the one checked.
                self.call("add", address=str(self.repo))
                other = self.base / "other"
                shutil.copytree(self.repo, other)
                self.call("add", address=str(other))
            finally:
                release.set()
            result = pending.result(timeout=5)
        self.assertEqual(result, self.call("list"))
        self.assertEqual(len(result["sources"]), 3)
        self.assertTrue(self.find(result, "sample")["installed"])
        self.assertFalse(self.find(result, "sample")["updateAvailable"])

    def test_manual_refresh_and_removal_win_over_slow_check(self):
        item = self.find(self.call("add", address=str(self.repo)), "sample")
        self.call("install", item)
        other = self.base / "other"
        shutil.copytree(self.repo, other)
        other_id = self.call("add", address=str(other))["sources"][-1]["id"]
        self.package.update(version="0.2.0")
        self.publish()
        fetched, release = threading.Event(), threading.Event()
        remote = self.hub.remote

        def pause_after_fetch(src, *args, **kwargs):
            rows = remote(src, *args, **kwargs)
            if src["address"] == str(self.repo.resolve()) and kwargs.get("background"):
                fetched.set()
                if not release.wait(20):
                    raise TimeoutError
            return rows

        with patch.object(self.hub, "request_public", return_value=(self.base / "hub-index.json").read_bytes()), \
                patch.object(self.hub, "remote", side_effect=pause_after_fetch), ThreadPoolExecutor(1) as executor:
            pending = executor.submit(self.hub.process, self.store, {"op": "checkUpdates"})
            try:
                self.assertTrue(fetched.wait(3))
                self.call("remove", item)
                self.call("forget", source=other_id)
                self.package.update(version="0.3.0")
                self.publish()
                manual = self.hub.process(self.store, {"op": "refresh"})
            finally:
                release.set()
            result = pending.result(timeout=5)
        self.assertEqual(result, manual)
        self.assertEqual(result, self.call("list"))
        self.assertEqual(len(result["sources"]), 2)
        self.assertFalse(self.find(result, "sample")["installed"])
        self.assertEqual(self.find(result, "sample")["package"]["version"], "0.3.0")

    def test_background_parallelism_is_bounded(self):
        for index in range(7):
            other = self.base / str(index)
            shutil.copytree(self.repo, other)
            self.call("add", address=str(other))
        gate = threading.Barrier(4, timeout=4)
        workers = set()

        def parallel_fetch(_src, **kwargs):
            workers.add(threading.get_ident())
            gate.wait()
            return self.hub.catalog((self.repo / "index.json").read_bytes())

        with patch.object(self.hub, "remote", side_effect=parallel_fetch):
            result = self.hub.process(self.store, {"op": "checkUpdates"})
        self.assertEqual(len(workers), 4)
        self.assertEqual(len(result["sources"]), 8)

    def test_background_skips_interactive_helpers_or_locked_keychain(self):
        for helper in (b"osxkeychain", b"manager", b"!open example"):
            with self.subTest(helper=helper), \
                    patch.object(self.hub, "keychain_unlocked", return_value=False), \
                    patch.object(self.hub.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, helper)):
                options = self.hub.background_git_options("https://example.invalid/org/hub", self.base, {})
                self.assertEqual(options, ["-c", "credential.interactive=false", "-c", "credential.helper="])

    def test_background_git_reuses_revision_and_suppresses_prompts_and_writes(self):
        hub = self.hub
        address = "https://example.invalid/team/hub"
        revision = "a" * 40

        def run(args, **kwargs):
            if "config" in args:
                return subprocess.CompletedProcess(args, 0, stdout=b"osxkeychain\n")
            self.assertIn("ls-remote", args)
            self.assertIn("credential.helper=", args)
            self.assertIn("credential.interactive=false", args)
            self.assertIn("get", " ".join(args))
            self.assertIn("credential-osxkeychain", " ".join(args))
            self.assertEqual(kwargs["env"]["GIT_ASKPASS"], "/usr/bin/false")
            self.assertEqual(kwargs["env"]["GIT_SSH_COMMAND"], "/usr/bin/false")
            self.assertEqual(kwargs["stdin"], subprocess.DEVNULL)
            return subprocess.CompletedProcess(args, 0, stdout=(revision + "\tHEAD\n").encode())

        with patch.object(hub, "keychain_unlocked", return_value=True), \
                patch.object(hub.subprocess, "run", side_effect=run) as commands:
            self.assertIsNone(hub.from_git(address, background=True, revision=revision))
        self.assertEqual(len(commands.call_args_list), 2)

    def community_index(self, **fields):
        self.publish()
        doc = json.loads((self.repo / "index.json").read_bytes())
        slug = self.package["id"]
        doc["disclosures"] = {slug: dict(reads="Calendar", saves="Event titles", example="Garden club")}
        package = json.dumps(self.package, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
        listing = dict(publisher="Garden-Team", repository="https://github.com/Garden-Team/collectors",
                       directory="packages/agenda", revision="1" * 40, version=self.package["version"],
                       digest=hashlib.sha256(package.encode()).hexdigest())
        doc["listings"] = {slug: listing | fields}
        return doc

    def refresh(self, doc):
        market = self.hub.Market(self.store)
        with patch.object(self.hub, "request_public", return_value=json.dumps(doc).encode()):
            market.run({"op": "refresh"})
        return self.call("list")

    def test_listing_follows_reviewed_version_from_cache_to_receipt(self):
        doc = self.community_index()
        listing = doc["listings"]["sample"]
        item = self.find(self.refresh(doc), "sample")
        self.assertEqual(item["listing"], listing)
        self.assertEqual(item["digest"], listing["digest"])
        self.assertNotIn("listing", item["package"])
        self.call("install", id=item["id"], digest=item["digest"], ok=False)
        revised = self.find(self.refresh(self.community_index(revision="2" * 40)), "sample")
        self.assertNotEqual(item["listingDigest"], revised["listingDigest"])
        self.call("install", item, ok=False)
        installed = self.find(self.call("install", revised), "sample")
        self.assertEqual(installed["installedListing"], revised["listing"])
        receipt = self.store / "installed/sample.json"
        self.assertEqual(json.loads(receipt.read_bytes())["listing"], revised["listing"])
        self.package["version"] = "0.2.0"
        newer = self.find(self.refresh(self.community_index(revision="3" * 40)), "sample")
        self.assertTrue(newer["updateAvailable"])
        self.assertEqual(newer["installedListing"], revised["listing"])
        self.assertEqual(newer["installedDisclosure"], installed["disclosure"])
        self.assertEqual(newer["installedPermissions"], installed["package"]["permissions"])
        self.assertEqual(newer["listing"]["revision"], "3" * 40)
        result = self.find(self.call("install", newer), "sample")
        self.assertFalse(result["updateAvailable"])
        self.assertEqual(result["installedListing"], newer["listing"])
        # Losing the feed leaves the original reviewed publication visible for removal.
        self.refresh(json.loads((self.base / "hub-index.json").read_bytes()))
        kept = self.find(self.call("list"), "sample")
        self.assertEqual(kept["listing"], newer["listing"])
        self.call("remove", kept)

    def test_community_worker_installs_from_the_reviewed_mirror_and_revokes_on_upgrade(self):
        runner = b"raise SystemExit('installation must never start this worker')"
        path = "connectors/sample/collect.py"
        files = {path: hashlib.sha256(runner).hexdigest()}
        self.package.update(name="个人日历", permissions=["local-client", "selected-files"],
                            runtime={"type": "python-worker-v1", "files": files})
        entry = self.find(self.refresh(self.community_index()), "sample")
        worker = self.store / "packages/sample" / entry["digest"] / "collect.py"
        market = self.hub.Market(self.store)
        request = dict(op="install", id=entry["id"], digest=entry["digest"],
                       listingDigest=entry["listingDigest"])
        with patch.object(self.hub, "request_public", return_value=b"changed"):
            with self.assertRaises(self.hub.Issue):
                market.run(request)
        self.assertFalse(worker.exists())
        with patch.object(self.hub, "request_public", return_value=runner) as fetch:
            market.run(request)
            fetch.assert_called_once_with(path)
        self.assertEqual(worker.read_bytes(), runner)
        grant = self.store / "grants" / (self.hub.sha(entry["id"].encode()) + ".json")
        grant.parent.mkdir()
        grant.write_text("{}")
        self.package.update(version="0.2.0", permissions=["local-client", "network"])
        new = self.find(self.refresh(self.community_index(revision="2" * 40)), "sample")
        self.assertEqual(new["installedPermissions"], ["local-client", "selected-files"])
        self.assertEqual(new["package"]["permissions"], ["local-client", "network"])
        with patch.object(self.hub, "request_public", return_value=runner):
            self.hub.Market(self.store).run(dict(op="install", id=new["id"], digest=new["digest"],
                                                  listingDigest=new["listingDigest"]))
        self.assertFalse(grant.exists())
        self.assertFalse(worker.exists())
        self.assertEqual(self.find(self.call("list"), "sample")["installedListing"], new["listing"])

    def test_reviewed_origin_cannot_be_changed_by_an_update(self):
        old = self.find(self.refresh(self.community_index()), "sample")
        self.call("install", old)
        self.package["version"] = "0.2.0"
        official = self.community_index()
        del official["listings"]
        for replacement in (self.community_index(publisher="Other", repository="https://github.com/Other/repo"),
                            self.community_index(repository="https://github.com/Garden-Team/new"),
                            self.community_index(directory=""), official):
            with self.subTest(replacement=replacement.get("listings")):
                item = self.find(self.refresh(replacement), "sample")
                self.assertTrue(item["installed"])
                self.assertFalse(item["canInstall"])
                self.assertFalse(item["updateAvailable"])
                self.assertTrue(item["publicationIssue"])
                self.assertEqual(item["listing"], old["listing"])
                self.assertEqual(item["digest"], old["digest"])
                self.call("install", item, ok=False)
        removed = self.call("remove", item)
        self.assertNotIn("sample", {e["package"]["id"] for e in removed["entries"]})
        # An older client could have installed this package before registration was required.
        receipt = dict(source=old["source"], package=self.package, listing=None,
                       digest=self.hub.manifest_digest(self.package))
        self.hub.atomic(self.store / "installed/sample.json", self.hub.encoded(receipt))
        legacy = self.find(self.call("list"), "sample")
        self.assertTrue(legacy["installed"] and legacy["unlisted"])
        self.assertFalse(legacy["canInstall"])
        self.package["version"] = "0.3.0"
        item = self.find(self.refresh(self.community_index()), "sample")
        self.assertTrue(item["publicationIssue"])
        self.assertFalse(item["canInstall"])
        self.assertIsNone(item.get("listing"))

    def test_invalid_listing_does_not_replace_the_last_good_catalog(self):
        accepted = self.find(self.refresh(self.community_index()), "sample")
        for changed in (dict(repository="https://github.com/Other/repo"),
                        dict(repository="https://github.com/Garden-Team/repo?x=y"),
                        dict(publisher="Bad/Name"), dict(directory="../outside"), dict(revision="main"),
                        dict(version="0.2.0"), dict(digest="f" * 64), dict(isDefault=True)):
            with self.subTest(changed=changed):
                bad = self.refresh(self.community_index(**changed))
                self.assertTrue(bad["sources"][0]["issue"])
                self.assertEqual(self.find(bad, "sample")["listing"], accepted["listing"])
        for changed in (dict(listings=[]), dict(listings={"other": accepted["listing"]}), dict(disclosures={})):
            with self.assertRaises(ValueError):
                self.hub.catalog(json.dumps(self.community_index() | changed).encode())

    def test_external_ownership_survives_promotion_to_default_market(self):
        # A third-party mirror can carry the same index, but cannot claim Hub review.
        index = self.community_index()
        (self.repo / "index.json").write_text(json.dumps(index))
        item = self.find(self.call("add", address=str(self.repo)), "sample")
        self.assertFalse(item["source"]["isDefault"])
        self.assertIsNone(item.get("listing"))
        self.call("install", item)
        self.package["version"] = "0.2.0"
        self.publish()
        self.package["version"] = "0.3.0"
        (self.base / "hub-index.json").write_text(json.dumps(self.community_index()))
        result = self.refresh(self.community_index())
        official, external = (e for e in result["entries"] if e["package"]["id"] == "sample")
        self.assertFalse(official["canInstall"])
        self.assertTrue(external["updateAvailable"])
        self.assertIsNone(external.get("listing"))
        self.call("install", external)
        result = self.call("remove", external)
        official, external = (e for e in result["entries"] if e["package"]["id"] == "sample")
        self.assertTrue(official["canInstall"])
        self.assertFalse(external["canInstall"])

    def test_refresh_retires_seeded_community_package_but_keeps_its_receipt(self):
        original = json.loads((self.base / "hub-index.json").read_bytes())
        doc = self.community_index()
        (self.base / "hub-index.json").write_text(json.dumps(doc))
        item = self.find(self.call("list"), "sample")
        self.assertEqual(item["listing"], doc["listings"]["sample"])
        self.call("install", item)
        kept = self.find(self.refresh(original), "sample")
        self.assertTrue(kept["installed"])
        self.assertTrue(kept["publicationIssue"])
        self.assertEqual(kept["listing"], item["listing"])
        self.assertFalse(kept["updateAvailable"])
        removed = self.call("remove", kept)
        self.assertNotIn("sample", {e["package"]["id"] for e in removed["entries"]})
        self.call("install", item, ok=False)

    def test_stale_or_corrupt_listing_cache_cannot_confer_official_status(self):
        doc = self.community_index()
        item = self.find(self.refresh(doc), "sample")
        cache = self.store / "sources.json"
        for listings in (None, {"sample": doc["listings"]["sample"] | {"revision": "HEAD"}},
                         {"sample": None}):
            with self.subTest(listings=listings):
                feeds = json.loads(cache.read_bytes())
                if listings is None:
                    del feeds[0]["listings"]
                else:
                    feeds[0]["listings"] = listings
                cache.write_text(json.dumps(feeds))
                self.assertNotIn("sample", {e["package"]["id"] for e in self.call("list")["entries"]})
                self.call("install", item, ok=False)
        item = self.find(self.refresh(doc), "sample")
        self.assertTrue(item["canInstall"])
        self.assertEqual(item["listing"], doc["listings"]["sample"])

    def test_unknown_legacy_receipt_does_not_become_official(self):
        doc = self.community_index()
        item = self.find(self.refresh(doc), "sample")
        self.call("install", item)
        path = self.store / "installed/sample.json"
        receipt = json.loads(path.read_bytes())
        del receipt["listing"]
        path.write_text(json.dumps(receipt))
        self.package["version"] = "0.2.0"
        official = self.community_index()
        del official["listings"]
        old = self.find(self.refresh(official), "sample")
        self.assertTrue(old["publisherUnknown"])
        self.assertTrue(old["publicationIssue"])
        self.assertFalse(old["canInstall"])
        self.call("remove", old)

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
