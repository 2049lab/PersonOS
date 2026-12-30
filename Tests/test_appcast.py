"""Offline release-policy checks plus opt-in tests with the official Sparkle binary."""
import argparse
import base64
from dataclasses import replace
import hashlib
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Scripts"))
import appcast as ac

PREVIEW = ac.Feed("v0.2.0-preview.5", 25, "升级前请备份。\nA & B < C", "26.0", 100,
                  base64.b64encode(bytes(range(64))).decode())
STABLE = replace(PREVIEW, tag="v0.2.0", build=26)
PUBLIC = base64.b64encode(bytes(range(32))).decode()


def fixture_app(folder, channel, key):
    contents = folder / "PersonOS.app/Contents"
    binary = contents / "Frameworks/Sparkle.framework/Sparkle"
    binary.parent.mkdir(parents=True)
    binary.write_bytes(b"framework fixture")
    return contents, {
        "CFBundleIdentifier": "com.personos.local", "PersonOSUpdateChannel": channel,
        "SUPublicEDKey": key, "SUFeedURL": f"{ac.FEEDS}/{channel}.xml", "LSMinimumSystemVersion": "26.0",
        "SUEnableAutomaticChecks": True, "SUVerifyUpdateBeforeExtraction": True, "SURequireSignedFeed": True,
        "SURequireFeedBundleIdentifier": True, "SUSignedFeedFailureExpirationInterval": 0,
        "SUAllowsKeyRotationBeforeExtraction": False, "SUAllowsAutomaticUpdates": False,
        "SUAutomaticallyUpdate": False, "SUShowReleaseNotes": True,
    }


class PolicyTests(unittest.TestCase):
    def test_channel_and_versions(self):
        for feed, channel in ((PREVIEW, "preview"), (STABLE, "stable"),
                              (replace(PREVIEW, tag="v0.3.0-beta.1"), "preview"),
                              (replace(PREVIEW, tag="v0.3.0-rc.1"), "preview")):
            with self.subTest(tag=feed.tag):
                root = ET.fromstring(feed.render(channel))
                self.assertEqual(root.findtext("channel/" + ac.SU + "bundleIdentifier"), ac.BUNDLE)
                item, = root.findall("channel/item")
                self.assertEqual(item.findtext(ac.SU + "channel"), None if channel == "stable" else "preview")
                self.assertEqual(item.findtext(ac.SU + "version"), str(feed.build))
                self.assertEqual(item.findtext(ac.SU + "shortVersionString"), feed.tag[1:].split("-")[0])
                self.assertEqual(item.findtext(ac.SU + "minimumSystemVersion"), "26.0")
                self.assertEqual(item.findtext("description"), feed.notes)
                self.assertEqual(item.find("description").get(ac.SU + "format"), "plain-text")
                self.assertEqual(item.find("enclosure").get("url"),
                                 f"https://github.com/2049lab/PersonOS/releases/download/{feed.tag}/"
                                 f"PersonOS-{feed.tag[1:]}-arm64.dmg")
                with self.assertRaises(ValueError):
                    feed.render("stable" if channel == "preview" else "preview")

    def test_excludes_legacy_and_invalid_items(self):
        for fail in (dict(tag="v0.2.0-preview.4"), dict(build=24), dict(notes=" "), dict(length=0),
                     dict(signature="invalid"), dict(minimum=""), dict(tag="latest")):
            with self.subTest(fields=fail), self.assertRaises(ValueError):
                replace(PREVIEW, **fail).render("preview")
        with self.assertRaises(ValueError):
            ac.read_feed(PREVIEW.render("preview"), "preview", PUBLIC)

    def test_pause_preserves_floor_and_requires_forward_fix(self):
        paused = ac.pause(PREVIEW)
        body = paused.render("preview")
        self.assertNotIn(b"<item", body)
        self.assertNotIn(b"enclosure", body)
        for previous in (None, paused):
            with self.assertRaises(ValueError):
                ac.pause(previous)
        for previous in (PREVIEW, paused):
            for stale in (PREVIEW, replace(PREVIEW, build=26),
                          replace(PREVIEW, tag="v0.2.0-preview.6", build=25)):
                with self.assertRaises(ValueError):
                    ac.require_advance(previous, stale)
            ac.require_advance(previous, replace(PREVIEW, tag="v0.2.0-preview.6", build=26))

    def test_bootstrap_requires_absent_git_and_public_paths(self):
        with tempfile.TemporaryDirectory() as folder, patch.object(ac, "git") as git, patch.object(ac, "download") as get:
            for tracked, present in ((b"tracked", False), (b"", True), (b"tracked", True)):
                git.return_value, get.return_value = tracked, present
                with self.assertRaises(ValueError):
                    ac.baseline(Path(folder), "stable", PUBLIC, True)
            git.return_value, get.return_value = b"", False
            self.assertIsNone(ac.baseline(Path(folder), "stable", PUBLIC, True))
            with self.assertRaises(ValueError):
                ac.baseline(Path(folder), "stable", PUBLIC, False)
            git.return_value = b"tracked"
            (Path(folder) / "current.xml").write_bytes(b"stale")
            with self.assertRaisesRegex(ValueError, "origin/main"):
                ac.baseline(Path(folder), "stable", PUBLIC, False)

    def test_404_is_the_only_bootstrap_exception(self):
        with patch.object(subprocess, "check_output") as call:
            for status in (b"403", b"500", b"404", b"302"):
                call.return_value = status
                with self.assertRaises(ValueError):
                    ac.download("https://example.com", Path("unused"), 100)
            call.return_value = b"404"
            self.assertFalse(ac.download("https://example.com", Path("unused"), 100, missing_ok=True))
            call.return_value = b"403"
            with self.assertRaises(ValueError):
                ac.download("https://example.com", Path("unused"), 100, missing_ok=True)

    def test_embedded_updater_required(self):
        with tempfile.TemporaryDirectory() as folder:
            contents, info = fixture_app(Path(folder), "stable", PUBLIC)
            self.assertEqual(ac.inspect_app(contents, info, "stable", PUBLIC), "26.0")
            for field in info.keys() - {"LSMinimumSystemVersion"}:
                with self.subTest(field=field), self.assertRaises(ValueError):
                    ac.inspect_app(contents, info | {field: None}, "stable", PUBLIC)
            with self.assertRaises(ValueError):
                ac.inspect_app(contents, info, "preview", PUBLIC)
            (contents / "Frameworks/Sparkle.framework/Sparkle").unlink()
            with self.assertRaises(ValueError):
                ac.inspect_app(contents, info, "stable", PUBLIC)

    def test_no_implicit_keychain_or_non_mac_release(self):
        for account, seed in ((None, None), ("", None), ("named", b"invalid"), (None, b"invalid")):
            with self.assertRaises(ValueError):
                ac.Signer(Path("unused"), account, seed)
        with tempfile.TemporaryDirectory() as folder:
            tool = Path(folder) / "sign_update"
            tool.write_bytes(b"modified tool")
            with self.assertRaisesRegex(ValueError, "sign_update"):
                ac.Signer(tool, "explicit", None)
        with tempfile.TemporaryDirectory() as folder, patch("sys.platform", "linux"):
            with self.assertRaisesRegex(ValueError, "macOS"):
                ac.release.verify(Path(folder), {}, {}, lambda *_: None)

    def test_reject_backport_and_reused_build_before_download(self):
        spec = dict(tag=STABLE.tag, previous=PREVIEW.tag, revision="a" * 40,
                    mac=dict(arch="arm64", bundled_chrome="1.0.0", requirements="Mac", sha256="0" * 64, build=26))
        with patch.object(ac.release, "check_tag"), patch.object(ac, "git", return_value=plistlib.dumps(
                {"CFBundleVersion": "26"})), patch.object(ac, "download") as get:
            for record in (spec, spec | {"backport": True}):
                with self.assertRaises(ValueError):
                    ac.verified_image(Path("unused"), record, "stable", PUBLIC)
            get.assert_not_called()


@unittest.skipUnless(os.getenv("PERSONOS_TEST_SPARKLE_BIN"), "Set PERSONOS_TEST_SPARKLE_BIN to test Sparkle on macOS")
class SparkleTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tool = Path(os.environ["PERSONOS_TEST_SPARKLE_BIN"]) / "sign_update"
        if sys.platform != "darwin" or not cls.tool.is_file():
            raise RuntimeError("Provide a verified Sparkle bin directory on macOS.")
        cls.signer, cls.key = cls.identity()

    @classmethod
    def identity(cls):
        # No Keychain, environment variables or key files. Only pipes carry the temporary seed.
        output = subprocess.check_output(["/usr/bin/swift", "-e", """
            import Foundation
            import CryptoKit
            let key = Curve25519.Signing.PrivateKey()
            print(key.rawRepresentation.base64EncodedString(), key.publicKey.rawRepresentation.base64EncodedString())
        """], timeout=180)
        seed, public = output.split()
        return ac.Signer(cls.tool, None, seed), public.decode()

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.xml = self.root / "candidate.xml"
        self.image = self.root / "PersonOS-0.2.0-preview.5-arm64.dmg"
        subprocess.run(["/usr/bin/hdiutil", "create", "-quiet", "-size", "1m", "-layout", "NONE",
                        "-type", "UDIF", self.image], check=True, timeout=60)

    def test_real_archive_wrong_signer_and_tampering(self):
        other, wrong_key = self.identity()
        signature = self.signer.archive(self.image)
        ac.verify_signature(self.key, signature, self.image)
        with self.assertRaises(ValueError):
            ac.verify_signature(wrong_key, signature, self.image)
        with self.assertRaises(ValueError):
            ac.verify_signature(self.key, other.archive(self.image), self.image)
        with self.image.open("r+b") as stream:
            stream.write(b"modified")
        with self.assertRaises(ValueError):
            ac.verify_signature(self.key, signature, self.image)
        self.assertNotEqual(subprocess.run([*self.signer.command, "--verify", self.image, signature],
                                           input=self.signer.seed, capture_output=True).returncode, 0)

    def test_signed_xml_and_unexpected_directives(self):
        _, wrong_key = self.identity()
        stable = replace(STABLE, length=self.image.stat().st_size, signature=self.signer.archive(self.image))
        body = stable.render("stable")
        data = self.signer.xml(self.xml, body)
        self.assertEqual(ac.read_feed(data, "stable", self.key), stable)
        for bad, channel, key in ((data, "preview", self.key), (data, "stable", wrong_key),
                                  (data + b"\n", "stable", self.key),
                                  (data.replace(b"A &amp;", b"Z &amp;"), "stable", self.key)):
            with self.assertRaises(ValueError):
                ac.read_feed(bad, channel, key)
        self.xml.write_bytes(data.replace(b"build=", b"BUILD="))
        self.assertNotEqual(subprocess.run([*self.signer.command, "--verify", self.xml],
                                           input=self.signer.seed, capture_output=True).returncode, 0)
        for old, new in ((b"https://github.com/", b"https://example.com/"),
                         (b"<item>", b"<item><sparkle:channel>preview</sparkle:channel>"),
                         (b"</item>", b"</item><item/>"), (b"com.personos.local", b"org.example")):
            bad = self.signer.xml(self.xml, body.replace(old, new))
            with self.assertRaises(ValueError):
                ac.read_feed(bad, "stable", self.key)

    def test_end_to_end_with_offline_release_and_mac_assessment_fixture(self):
        image = self.image.read_bytes()
        digest = hashlib.sha256(image).hexdigest()
        name = self.image.name
        assets = {name: image, name + ".sha256": f"{digest}  {name}\n".encode()}
        record = self.root / "release.toml"
        record.write_text(f'''tag = "{PREVIEW.tag}"
previous = "v0.2.0-preview.4"
revision = "{'a' * 40}"
[mac]
build = {PREVIEW.build}
arch = "arm64"
bundled_chrome = "1.0.0"
requirements = "macOS 26"
sha256 = "{digest}"
''')
        notes = self.root / "notes.txt"
        notes.write_text(PREVIEW.notes)
        contents, info = fixture_app(self.root, "preview", self.key)
        current = None

        def git(operation, *args):
            if operation == "ls-tree":
                return b"tracked" if current else b""
            if args[0].startswith("refs/tags/"):
                return plistlib.dumps({"CFBundleVersion": "24"})
            return current

        def download(url, dest, limit, *, missing_ok=False):
            if url == ac.FEEDS + "/preview.xml":
                if current is None:
                    self.assertTrue(missing_ok)
                    return False
                dest.write_bytes(current)
            else:
                base = f"{ac.release.REPO}/releases/download/{PREVIEW.tag}/"
                self.assertTrue(url.startswith(base))
                dest.write_bytes(assets[url.removeprefix(base)])
            return True

        def run(command, path=self.xml, require_active=False):
            args = argparse.Namespace(command=command, feed=path, output=path, record=record,
                                      notes=notes, bootstrap=current is None, require_active=require_active,
                                      sparkle_bin=self.tool.parent, account=None, seed=self.signer.seed)
            with tempfile.TemporaryDirectory(dir=self.root) as folder:
                return ac.run(args, Path(folder), "preview", self.key)

        with (patch.object(ac, "git", git), patch.object(ac, "download", download),
              patch.object(ac.release, "check_tag"),
              patch.object(ac.release, "check_mac", lambda image, spec, inspect: inspect(contents, info))):
            feed = run("stage")
            self.assertEqual(run("check"), feed)
            self.assertEqual(feed.notes, PREVIEW.notes)
            current = self.xml.read_bytes()
            self.assertEqual(run("live", require_active=True), feed)
            with self.assertRaisesRegex(ValueError, "Increase"):
                run("check")
            assets[name] = b"modified"
            with self.assertRaisesRegex(ValueError, "checksum"):
                run("live")
            withdrawn = self.root / "withdrawn.xml"
            self.assertEqual(run("pause", withdrawn), ac.pause(feed))
            self.assertTrue(run("check", withdrawn).paused)
            with self.assertRaisesRegex(ValueError, "reviewed bytes"):
                run("live", withdrawn)
            current = withdrawn.read_bytes()
            self.assertTrue(run("live", withdrawn).paused)
            with self.assertRaisesRegex(ValueError, "paused"):
                run("live", withdrawn, require_active=True)
            with self.assertRaisesRegex(ValueError, "Increase"):
                run("check")


if __name__ == "__main__":
    unittest.main()
