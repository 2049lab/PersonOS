"""Exercise release boundaries using only synthetic credentials and temporary paths."""
import base64
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Scripts"))
import announce
import appcast
import public_build

KEY = base64.b64encode(bytes(range(32))).decode()


class DeliveryTests(unittest.TestCase):
    def test_public_build_requires_explicit_key_and_channel(self):
        for channel, key in (("", KEY), ("foo", KEY), ("preview", ""),
                             ("stable", base64.b64encode(bytes(32)).decode())):
            with self.subTest(channel=channel, key=key), self.assertRaises(ValueError):
                public_build.validate(channel, key, 25, 24)
        with self.assertRaises(ValueError):
            public_build.validate("preview", KEY, 24, 24)
        public_build.validate("preview", KEY, 25, 24)

    def test_no_unverified_downgrade_or_paused_notices(self):
        with tempfile.TemporaryDirectory() as directory, patch.object(appcast, "run") as verify:
            root = Path(directory)
            target = root / "preview"
            verify.side_effect = ValueError("mismatched bytes")
            with self.assertRaises(ValueError):
                announce.announce(root, "preview", KEY, root / "record")
            self.assertTrue(verify.call_args.args[0].require_active)
            self.assertEqual(verify.call_args.args[0].command, "live")
            self.assertFalse(target.exists())
            verify.side_effect = None
            verify.return_value = appcast.Feed("v0.2.0-preview.5", 25)
            with self.assertRaises(ValueError):
                announce.announce(root, "preview", KEY, root / "record")
            self.assertFalse(target.exists())
            verify.return_value = appcast.Feed("v0.2.0-preview.5", 25, signature="fixture")
            self.assertEqual(announce.announce(root, "preview", KEY, root / "record"), 25)
            self.assertEqual(target.read_text(), "25\n")
            self.assertFalse((root / "stable").exists())
            for build in (25, 24):
                verify.return_value = appcast.Feed("v0.2.0-preview.5", build, signature="fixture")
                with self.assertRaises(ValueError):
                    announce.announce(root, "preview", KEY, root / "record")
                self.assertEqual(target.read_text(), "25\n")

    def test_release_records_match_both_sources(self):
        spec = {"revision": "1" * 40, "mac": {"build": 25}}
        info = {"PersonOSSourceRevision": "1" * 40, "PersonOSHubRevision": "2" * 40}
        with patch("subprocess.check_output", return_value=b"2" * 40 + b"\n"):
            appcast.release.check_provenance(info, spec)
            for key in info:
                with self.subTest(key=key), self.assertRaises(ValueError):
                    appcast.release.check_provenance(info | {key: "0" * 40}, spec)
        appcast.release.check_provenance({}, {"mac": {"build": 24}})

    def test_hosted_destinations_opt_in(self):
        root = Path(__file__).resolve().parents[1]
        for name in ("Mac/Info.plist", "iPhone/project.yml"):
            self.assertNotIn("PersonOSEnableHostedLibrary", (root / name).read_text())


if __name__ == "__main__":
    unittest.main()
