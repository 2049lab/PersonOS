"""Exercise Developer ID preflight and signing commands offline using invented identities."""
from __future__ import annotations

import contextlib
import importlib.util
import io
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[1] / "Scripts/sign-developer-id.py"
spec = importlib.util.spec_from_file_location("developer_id", SCRIPT)
signer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(signer)

NAME = "Developer ID Application: Example Studio (ABCDE12345)"
FINGERPRINT = "ABCD" * 10
IDENTITIES = f"""
  1) {FINGERPRINT} "{NAME}"
  2) {"1" * 40} "Apple Development: Example (ABCDE12345)"
  3) {"2" * 40} "Developer ID Installer: Example Studio (ABCDE12345)"
  4) {"3" * 40} "{NAME}" (CSSMERR_TP_CERT_EXPIRED)
"""
MACH = bytes.fromhex("cffaedfe")


class SigningTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.app = Path(work.name) / "staging space" / "PersonOS.app"
        self.widget = self.app / "Contents/PlugIns/PersonOSWidget.appex"
        for bundle, name, suffix in [(self.app, "PersonOS", ""), (self.widget, "PersonOSWidget", ".widget")]:
            self.put(bundle / "Contents/Info.plist", plistlib.dumps({
                "CFBundleIdentifier": "com.personos.local" + suffix, "CFBundleExecutable": name,
            }))
            self.put(bundle / "Contents/MacOS" / name)
        for helper in ("PersonOSBridge", "PersonOSVision", "agentsview-reader", "pico-node", "opencode", "personos-node"):
            self.put(self.app / "Contents/Helpers" / helper)
        runtime = self.app / "Contents/Resources/Runtime"
        self.put(runtime / "Archive/bin/python3.11")
        self.put(runtime / "Archive/lib/python3.11/load.so")
        self.put(runtime / "Archive/lib/python3.11/site-packages/.dylibs/demo.dylib", bytes.fromhex("cafebabe"))
        self.put(self.app / "Contents/Resources/plain.js", b"// fixture")
        self.identities = self.enter_patch(patch.object(subprocess, "check_output", return_value=IDENTITIES))
        self.command = self.enter_patch(patch.object(subprocess, "run"))

    def enter_patch(self, mock):
        result = mock.start()
        self.addCleanup(mock.stop)
        return result

    @staticmethod
    def put(path, contents=MACH):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(contents)

    def invoke(self, *args):
        with patch.object(sys, "argv", [str(SCRIPT), *map(str, args)]), contextlib.redirect_stdout(io.StringIO()) as out:
            signer.main()
            return out.getvalue()

    def test_resolve_exact_name_or_fingerprint(self):
        self.assertEqual(self.invoke("--resolve-identity", "--identity", NAME), FINGERPRINT + "\n")
        self.assertEqual(signer.resolve_identity(FINGERPRINT.lower()), FINGERPRINT)
        self.command.assert_not_called()

    def test_no_implicit_or_ambiguous_identity(self):
        for candidate in ["-", "Example Studio", "Developer ID Application", "1" * 40, "2" * 40, "3" * 40]:
            with self.subTest(candidate=candidate), self.assertRaises(ValueError):
                self.invoke(self.app, "--identity", candidate)
        self.identities.return_value += f' 5) {"4" * 40} "{NAME}"\n'
        with self.assertRaises(ValueError):
            signer.resolve_identity(NAME)
        self.command.assert_not_called()

    def test_no_signing_without_identity_or_when_inspecting(self):
        for args in [(self.app,), (self.app, "--dry-run", "--identity", NAME),
                     (self.app, "--resolve-identity", "--identity", NAME)]:
            with self.subTest(args=args), contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
                self.invoke(*args)
        self.identities.assert_not_called()
        self.command.assert_not_called()

    def test_read_only_dry_run(self):
        def files():
            return {path: path.read_bytes() for path in self.app.rglob("*") if path.is_file()}

        before = files()
        plan = self.invoke(self.app, "--dry-run")
        self.assertIn("11 targets", plan)
        self.assertEqual(plan.count("allow-jit"), 2)
        self.assertEqual(plan.count("automation.apple-events"), 1)
        self.assertEqual(before, files())
        self.identities.assert_not_called()
        self.command.assert_not_called()

    def test_preflight_rejects_layout_changes_before_signing(self):
        extra = self.app / "Contents/Resources/extra"
        self.put(extra)
        with self.assertRaisesRegex(ValueError, "Unexpected Mach-O"):
            self.invoke(self.app, "--identity", NAME)
        extra.unlink()
        self.put(self.widget / "Contents/Info.plist", plistlib.dumps({"CFBundleIdentifier": "wrong"}))
        with self.assertRaisesRegex(ValueError, "identifier"):
            self.invoke(self.app, "--identity", NAME)
        self.command.assert_not_called()

    def test_requires_bundled_node(self):
        (self.app / "Contents/Helpers/personos-node").unlink()
        with self.assertRaisesRegex(ValueError, "personos-node"):
            signer.signing_order(self.app)
        self.command.assert_not_called()

    def test_rejects_links_and_missing_interpreters(self):
        interpreter = self.app / "Contents/Resources/Runtime/Archive/bin/python3.11"
        other = self.app.parent / "external"
        interpreter.rename(other)
        with self.assertRaisesRegex(ValueError, "Missing Mach-O"):
            signer.signing_order(self.app)
        interpreter.symlink_to(other)
        with self.assertRaisesRegex(ValueError, "link"):
            signer.signing_order(self.app)
        interpreter.unlink()
        os.link(other, interpreter)
        with self.assertRaisesRegex(ValueError, "hard-linked"):
            signer.signing_order(self.app)

    def add_sparkle(self):
        info = self.app / "Contents/Info.plist"
        config = plistlib.loads(info.read_bytes())
        config.update(SUPublicEDKey="fixture", SUFeedURL="https://example.invalid/stable.xml")
        self.put(info, plistlib.dumps(config))
        framework = self.app / "Contents/Frameworks/Sparkle.framework"
        version = framework / "Versions/B"
        for name in ("Sparkle", "Autoupdate", "Updater.app/Contents/MacOS/Updater"):
            self.put(version / name)
        self.put(version / "Resources/Info.plist", plistlib.dumps({
            "CFBundleIdentifier": "org.sparkle-project.Sparkle", "CFBundleExecutable": "Sparkle",
            "CFBundleShortVersionString": "2.11.2",
        }))
        self.put(version / "Updater.app/Contents/Info.plist", plistlib.dumps({
            "CFBundleIdentifier": "org.sparkle-project.Sparkle.Updater", "CFBundleExecutable": "Updater",
        }))
        (framework / "Versions/Current").symlink_to("B")
        for name in ("Sparkle", "Resources", "Autoupdate", "Updater.app"):
            (framework / name).symlink_to("Versions/Current/" + name)
        return framework

    def test_sparkle_order_and_links(self):
        framework = self.add_sparkle()
        version = framework / "Versions/B"
        self.assertEqual(signer.signing_order(self.app)[-5:], [
            version / "Autoupdate", version / "Updater.app", framework, self.widget, self.app,
        ])
        current = framework / "Versions/Current"
        current.unlink()
        with self.assertRaisesRegex(ValueError, "Missing framework link"):
            signer.signing_order(self.app)
        current.symlink_to("../../external")
        with self.assertRaisesRegex(ValueError, "Unexpected link"):
            self.invoke(self.app, "--identity", NAME)
        self.command.assert_not_called()

    def test_sparkle_does_not_allow_other_code(self):
        framework = self.add_sparkle()
        version = framework / "Versions/B"
        self.put(version / "another-helper")
        with self.assertRaisesRegex(ValueError, "Unexpected Mach-O"):
            signer.signing_order(self.app)
        (version / "another-helper").unlink()
        self.put(version / "Updater.app/Contents/Info.plist", plistlib.dumps({"CFBundleIdentifier": "wrong"}))
        with self.assertRaisesRegex(ValueError, "identifier"):
            signer.signing_order(self.app)

    def test_sparkle_requires_matching_configuration(self):
        info = self.app / "Contents/Info.plist"
        original = info.read_bytes()
        framework = self.add_sparkle()
        configured = info.read_bytes()
        self.put(info, original)
        with self.assertRaisesRegex(ValueError, "configuration"):
            signer.signing_order(self.app)
        self.put(info, configured)
        framework.rename(self.app.parent / "removed")
        with self.assertRaisesRegex(ValueError, "configuration"):
            signer.signing_order(self.app)

    def test_inside_out_and_least_privilege(self):
        signed, verified, grants = [], [], {}

        def command(args, *, check, timeout):
            self.assertTrue(check)
            self.assertGreater(timeout, 0)
            target = args[-1]
            if "--verify" in args:
                self.assertIn("--strict", args)
                self.assertIn("--all-architectures", args)
                self.assertEqual("--deep" in args, target == self.app)
                policy = next(flag for flag in args if str(flag).startswith("-R="))
                self.assertIn("anchor apple generic", policy)
                self.assertIn("100.6.1.13", policy)
                self.assertIn(FINGERPRINT, policy)
                verified.append(target)
                return
            signed.append(target)
            if target.name == "personos-node":
                self.assertEqual(args[args.index("--identifier") + 1], "com.personos.node")
            self.assertNotIn("--deep", args)
            self.assertIn("--timestamp", args)
            self.assertEqual(args[args.index("--options") + 1], "runtime")
            self.assertEqual(args[args.index("--sign") + 1], FINGERPRINT)
            if "--entitlements" in args:
                path = Path(args[args.index("--entitlements") + 1])
                grants[target.name] = plistlib.loads(path.read_bytes())

        self.command.side_effect = command
        self.invoke(self.app, "--identity", NAME)
        self.assertEqual(signed, verified)
        self.assertEqual(len(set(signed)), 11)
        self.assertEqual([path.suffix for path in signed[:2]], [".dylib", ".so"])
        self.assertEqual(signed[-2:], [self.widget, self.app])
        self.assertEqual(grants, {
            "PersonOS.app": {"com.apple.security.device.audio-input": True,
                               "com.apple.security.automation.apple-events": True},
            "PersonOSWidget.appex": {"com.apple.security.app-sandbox": True},
            "opencode": {"com.apple.security.cs.allow-jit": True},
            "pico-node": {"com.apple.security.cs.allow-jit": True},
        })

    def test_failed_verification_stops_before_outer_signature(self):
        self.command.side_effect = [None, subprocess.CalledProcessError(1, "codesign")]
        with self.assertRaises(subprocess.CalledProcessError):
            self.invoke(self.app, "--identity", NAME)
        self.assertEqual(self.command.call_count, 2)


if __name__ == "__main__":
    unittest.main()
