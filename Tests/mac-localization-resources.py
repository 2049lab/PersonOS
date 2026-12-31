"""Offline localization regressions. Never mutate the source catalogs."""
import ast
from contextlib import redirect_stdout
import importlib.util
import io
import json
from pathlib import Path
import plistlib
import re
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("localization", ROOT / "Scripts/mac-localizations.py")
mac = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mac)


class Resources(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        (ROOT / ".build").mkdir(exist_ok=True)
        cls.scratch = tempfile.TemporaryDirectory(dir=ROOT / ".build")
        cls.addClassCleanup(cls.scratch.cleanup)
        cls.tmp = Path(cls.scratch.name)
        cls.keys, cls.left = mac.scan()

    def test_missing_stale_blank_format_and_duplicates(self):
        source = {"同步 %@": "同步 %@"}
        invalid = [
            ({}, "missing"),
            ({"同步 %@": "Sync %@", "取消": "Cancel"}, "unused"),
            ({"同步 %@": " "}, "missing English"),
            ({"同步 %@": "同步项目 %@"}, "missing English"),
            ({"同步 %@": "Sync"}, "placeholder mismatch"),
            ({"同步 %@": "Sync %2$@"}, "placeholder mismatch"),
            ({"同步 %@": "Sync %lld"}, "invalid format"),
        ]
        for words, message in invalid:
            with self.subTest(words=words), patch.object(mac, "translations", return_value=words):
                with self.assertRaisesRegex(ValueError, message):
                    mac.check("Localizable", source)
        self.assertEqual(mac.slots("%@ %@"), mac.slots("%2$@ %1$@"))
        self.assertEqual(mac.key_for(r"共 \(String(count)) 项"), "共 %@ 项")
        with self.assertRaisesRegex(ValueError, "duplicate key"):
            json.loads('{"资料":"Data","资料":"Files"}', object_pairs_hook=mac.unique)
        with tempfile.TemporaryDirectory(dir=self.tmp) as directory:
            with patch.object(mac, "CATALOG", Path(directory)):
                for name in ("Main", "Other"):
                    (Path(directory) / (name + ".en.json")).write_text('{"手记":"Note"}')
                with self.assertRaisesRegex(ValueError, "duplicate UI key"):
                    mac.translations()

    def test_unwrapped_text_and_compiler_inference(self):
        # A localized word on the same line must not conceal another Chinese label.
        path = self.tmp / "Mixed.swift"
        path.write_text('Text(flag ? String(localized: "开始") : "忘记翻译")')
        with patch.object(mac, "swift_files", return_value=[path]):
            keys, left = mac.scan()
        self.assertIn("开始", keys)
        self.assertIn("忘记翻译", left[0][2])
        lines = self.left + list(mac.auxiliary_lines())
        with redirect_stdout(io.StringIO()):
            for altered in [lines + left, lines + [lines[0]], lines[1:]]:
                with self.assertRaises(ValueError):
                    mac.review(altered, True, None)
        table = {"tables": {"Localizable": [{"key": "%lld 项"}]}}
        (self.tmp / "Mixed.stringsdata").write_text(json.dumps(table))
        with self.assertRaisesRegex(ValueError, "compiler-generated"):
            mac.compiled_keys(self.tmp, {"%@ 项": {}})

    def test_pinned_disclosures_and_worker_messages(self):
        # The app must explain precisely the version the user is approving.
        # Never use an older translation for a changed permission description.
        hub = mac.load(ROOT / "Hub/index.json")
        packages = hub["connectors"] + hub["scoped"] + hub["support"]
        collectors = {p["id"] for p in packages if p["kind"] == "collector"}
        disclosures = hub["disclosures"]
        self.assertEqual(collectors, disclosures.keys())
        scope = (ROOT / "Mac/App/HubCatalogLabels.swift").read_text()
        bindings = re.findall(
            r'case \("([^"]+)", "([^"]+)", "([^"]+)"\):\s+'
            r'reads = String\(localized: "([^"]+)"\)\s+saves = String\(localized: "([^"]+)"\)', scope
        )
        # Installed copies still need the original permission text after delisting.
        catalog_spec = importlib.util.spec_from_file_location("catalog", ROOT / "Hub/scripts/catalog.py")
        catalog = importlib.util.module_from_spec(catalog_spec)
        catalog_spec.loader.exec_module(catalog)
        self.assertFalse(collectors & catalog.OFFICIAL_UNLISTED)
        for package in catalog.OFFICIAL_UNLISTED:
            disclosures[package] = mac.load(ROOT / "Hub/connectors" / package / "disclosure.json")
        self.assertCountEqual([binding[0] for binding in bindings], disclosures.keys())
        for package, reads, saves, reads_key, saves_key in bindings:
            expected = disclosures[package]
            self.assertEqual((reads, saves), (expected["reads"], expected["saves"]))
            self.assertEqual((reads_key, saves_key), (reads, saves))
            self.assertIn(reads_key, self.keys)
            self.assertIn(saves_key, self.keys)
            self.assertNotIn(expected["example"], self.keys)
        worker = ast.parse((ROOT / "Mac/Kristal/hub.py").read_text())
        messages = {node.value for node in ast.walk(worker)
                    if isinstance(node, ast.Constant) and isinstance(node.value, str) and mac.HAN.search(node.value)}
        mapped = {raw for raw, key in re.findall(r'case "([^"]+)": String\(localized: "([^"]+)"\)', scope)
                  if raw == key}
        self.assertEqual(messages, mapped | {"本地安装"})
        self.assertFalse(messages - self.keys.keys())

    def test_reader_bindings(self):
        reader = ROOT / "Mac/Kristal"
        native = (ROOT / "Mac/Insights/KnowledgeCards.swift").read_text()
        interface = native.split("private static let interface:", 1)[1].split("\n    ]", 1)[0]
        fields = dict(re.findall(r'"(\w+)": String\(localized: "([^"]+)"\)', interface))
        script = (reader / "cards.js").read_text() + (reader / "galaxy.js").read_text()
        used = set(re.findall(r'data-ui-[a-z]+="(\w+)"', (reader / "cards.html").read_text()))
        used.update(re.findall(r"\bui\.(\w+)", script))
        self.assertTrue(used)
        self.assertEqual(set(fields), used)
        self.assertFalse(set(fields.values()) - self.keys.keys())

    def test_installed_tables(self):
        for target in ("widget", "sayver", "mac"):
            dest = self.tmp / target
            with redirect_stdout(io.StringIO()):
                mac.validate_and_stage(self.keys, dest, target)
            for table in (dest / "en.lproj").glob("*.strings"):
                def read(language):
                    return plistlib.loads((dest / (language + ".lproj") / table.name).read_bytes())
                en, zh = read("en"), read("zh-Hans")
                self.assertTrue(en)
                self.assertEqual(en.keys(), zh.keys())
                self.assertEqual(zh, read("zh-Hant"))
                self.assertFalse(any(mac.HAN.search(text) for text in en.values()))
                if table.stem == "Localizable":
                    self.assertEqual(zh, {key: key for key in en})
            self.assertTrue((dest / "en.lproj/Localizable.strings").exists())
        self.assertTrue((self.tmp / "sayver/en.lproj/InfoPlist.strings").exists())
        self.assertTrue((self.tmp / "mac/zh-Hans.lproj/CloudPreview.strings").exists())


if __name__ == "__main__":
    unittest.main()
