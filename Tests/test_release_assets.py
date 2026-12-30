"""Guard the links users follow and the exact bytes sent to GitHub."""
import base64
import hashlib
import json
from pathlib import Path
import runpy
import tempfile
import tomllib
import unittest
from unittest.mock import patch
import zipfile

ROOT = Path(__file__).resolve().parents[1]
RELEASE = ROOT / "docs/releases"
tool = runpy.run_path(str(ROOT / "Scripts/release.py"))


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        self.spec = tomllib.loads((RELEASE / "current.toml").read_text())
        self.template = (RELEASE / "notes.md").read_text()

    def test_browser_refuses_an_outdated_catalog_before_loading_the_extension(self):
        stage = runpy.run_path(str(ROOT / "Scripts/prepare-browser.py"))["stage"]
        with tempfile.TemporaryDirectory() as tmp:
            contents = Path(tmp) / "Contents"
            index = contents / "Resources/Kristal/hub-index.json"
            index.parent.mkdir(parents=True)
            catalog = json.loads((ROOT / "Hub/index.json").read_bytes())
            browser, = [row for row in catalog["connectors"] + catalog["scoped"] if row["id"] == "browser"]
            browser["version"] = "0.5.1"
            before = json.dumps(catalog).encode()
            index.write_bytes(before)
            with patch.dict(stage.__globals__, preview=lambda: self.fail("Fetched an unreviewed version")):
                with self.assertRaisesRegex(ValueError, "Hub browser version"):
                    stage(contents)
            self.assertEqual(index.read_bytes(), before)

    def test_downloads_in_both_languages(self):
        for name in ("README.md", "README.zh-CN.md"):
            text = (ROOT / name).read_text()
            with self.subTest(name=name):
                self.assertIn('/releases/tag/' + self.spec["tag"] + '"', text)
                self.assertNotIn("signed.dmg.sha256", text)
                mac = tool["render"](self.spec, self.template)[0]["mac"]
                base = "/releases/download/" + self.spec["tag"] + "/" + mac
                self.assertIn(base + ")", text)
                self.assertIn(base + ".sha256)", text)
                self.assertIn("shasum -a 256 -c " + mac + ".sha256", text)
                if "chrome" in self.spec:
                    self.assertIn(self.spec["chrome"]["version"], text)
                    self.assertIn("Chrome " + str(self.spec["chrome"]["minimum"]), text)
                    prefix = "Build " if name == "README.md" else "构建号 "
                    self.assertIn(prefix + str(self.spec["mac"]["build"]), text)
        self.assertNotIn("*-signed.dmg.sha256", (ROOT / "docs/install-mac-signed.txt").read_text())

    def test_homebrew_and_multi_mac_entry_points(self):
        command = "brew install 2049lab/tap/personos"
        for name in ("README.md", "README.zh-CN.md"):
            text = (ROOT / name).read_text()
            self.assertIn(command, text)
            self.assertIn("https://github.com/2049lab/homebrew-tap", text)
            self.assertIn("使用这台 Mac 托管", text)
            self.assertIn("连接已有主机", text)
        self.assertIn(command, self.template)

    def test_channel_order(self):
        parse = tool["version_key"]
        for earlier, later in [
            ("v0.2.0-preview.4", "v0.2.0-preview.10"),
            ("v0.2.0-preview.10", "v0.2.0-rc.1"),
            ("v0.2.0-rc.2", "v0.2.0"),
            ("v0.2.0", "v0.3.0-beta.1"),
        ]:
            self.assertLess(parse(earlier), parse(later))
        for invalid in ("v0.2.0-beta.1", "v0.3.0-preview.1", "v0.3.0-beta.0",
                        "v0.3.0-beta.01", "v0.03.0", "v1.2.3-signed", "v1.2", "latest"):
            with self.subTest(tag=invalid), self.assertRaises(ValueError):
                parse(invalid)

    def test_public_notes_and_assets(self):
        names, notes, payload = tool["render"](self.spec, self.template)
        self.assertEqual(payload["name"], "PersonOS " + self.spec["tag"])
        self.assertEqual(payload["prerelease"], "-" in self.spec["tag"])
        self.assertEqual(payload["target_commitish"], self.spec["revision"])
        current = not payload["prerelease"] and not self.spec.get("backport")
        self.assertEqual(payload["make_latest"], "true" if current else "false")
        self.assertEqual(payload["body"], notes)
        self.assertNotRegex(notes, r"(?m)^(?:#+ |<summary>).*?[\u4e00-\u9fff]")
        for name in names.values():
            self.assertEqual(notes.count("/" + self.spec["tag"] + "/" + name + ")"), 1)
            self.assertEqual(notes.count("/" + name + ".sha256)"), 1)
            self.assertIn("shasum -a 256 -c " + name + ".sha256", notes)
        self.assertNotIn("{{", notes)
        self.assertNotIn("-signed.dmg", notes)
        if "chrome" in names:
            self.assertEqual(names["chrome"], "PersonOS-Chrome-Extension-" + self.spec["chrome"]["version"] + ".zip")

    def test_stable_mac_only(self):
        self.spec.pop("chrome", None)
        self.spec.update(tag="v1.0.0", previous="v1.0.0-rc.2", backport=False)
        names, notes, payload = tool["render"](self.spec, "A release.\n\n## Downloads\n\n{{downloads}}\n\n{{checksums}}")
        self.assertEqual(names, {"mac": "PersonOS-1.0.0-arm64.dmg"})
        self.assertNotIn("Chrome", notes)
        self.assertFalse(payload["prerelease"])
        self.assertEqual(payload["make_latest"], "true")
        self.spec.update(backport=True)
        payload = tool["render"](self.spec, "{{downloads}}\n{{checksums}}")[2]
        self.assertEqual(payload["make_latest"], "false")

    def test_invalid_plan(self):
        for update in ({"previous": self.spec["tag"]}, {"tag": "preview"},
                       {"mac": dict(self.spec["mac"], sha256="not-a-hash")}):
            with self.assertRaises(ValueError):
                tool["render"](self.spec | update, self.template)
        with self.assertRaises(ValueError):
            tool["render"](self.spec, self.template + "{{unknown}}")

    def test_public_zip_requires_matching_key_and_version(self):
        key = b"example public extension key"
        identity = hashlib.sha256(key).hexdigest()[:32].translate(str.maketrans("0123456789abcdef", "abcdefghijklmnop"))
        chrome = dict(id=identity, version="0.5.3", minimum=116)
        manifest = dict(manifest_version=3, version="0.5.3", minimum_chrome_version="116")
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "preview.zip"
            with zipfile.ZipFile(path, "w") as archive:
                archive.writestr("manifest.json", json.dumps(manifest))
            with self.assertRaises(ValueError):
                tool["check_chrome"](path, chrome)
            manifest["key"] = base64.b64encode(key).decode()
            with zipfile.ZipFile(path, "w") as archive:
                archive.writestr("manifest.json", json.dumps(manifest))
            tool["check_chrome"](path, chrome)
            for update in ({"id": "a" * 32}, {"version": "0.5.4"}, {"minimum": 118}):
                with self.assertRaises(ValueError):
                    tool["check_chrome"](path, chrome | update)

    def test_build_record(self):
        info = dict(CFBundleShortVersionString="0.3.0", CFBundleVersion="25")
        spec = self.spec | {"tag": "v0.3.0-beta.1", "mac": {"build": 25}}
        tool["check_build"](info, spec)
        for update in ({"CFBundleVersion": "24"}, {"CFBundleShortVersionString": "0.2.0"}):
            with self.assertRaises(ValueError):
                tool["check_build"](info | update, spec)

    def test_download_table_uses_chrome_minimum(self):
        if "chrome" in self.spec:
            self.spec["chrome"]["minimum"] = 127
            notes = tool["render"](self.spec, self.template)[1]
            self.assertEqual(notes.count("Chrome 127+"), 1)

    @patch("sys.platform", "linux")
    def test_stage_and_verify(self):
        self.spec.pop("chrome", None)
        data = b"example disk image"
        self.spec["mac"]["sha256"] = hashlib.sha256(data).hexdigest()
        with tempfile.TemporaryDirectory() as tmp:
            source, output = Path(tmp) / "private-name.dmg", Path(tmp) / "release"
            source.write_bytes(data)
            names, notes, payload = tool["render"](self.spec, "{{downloads}}\n{{checksums}}")
            tool["stage"](output, self.spec, {"mac": source}, names, notes, payload)
            assets = output / "assets"
            tool["verify"](assets, self.spec, names)
            with self.assertRaises(FileExistsError):
                tool["stage"](output, self.spec, {"mac": source}, names, notes, payload)
            checksum = assets / (names["mac"] + ".sha256")
            checksum.write_text(checksum.read_text().replace(names["mac"], source.name))
            with self.assertRaises(ValueError):
                tool["verify"](assets, self.spec, names)
            source.write_bytes(b"different build")
            with self.assertRaises(ValueError):
                tool["stage"](Path(tmp) / "other", self.spec, {"mac": source}, names, notes, payload)
            self.assertFalse((Path(tmp) / "other").exists())


if __name__ == "__main__":
    unittest.main()
