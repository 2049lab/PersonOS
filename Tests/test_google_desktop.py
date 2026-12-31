"""Check both official and unconfigured builds without reading any real OAuth file."""
import json
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest


class DesktopConfigurationTest(unittest.TestCase):
    def test_build_configuration_is_opt_in_and_does_not_survive_a_rebuild(self):
        script = Path(__file__).resolve().parents[1] / "Scripts/configure-google.py"
        original = {"CFBundleName": "Example"}
        with tempfile.TemporaryDirectory() as directory:
            info = Path(directory) / "Info.plist"
            config = Path(directory) / "desktop.json"
            info.write_bytes(plistlib.dumps(original))
            client = {"client_id": "123-test.apps.googleusercontent.com", "client_secret": "fictional"}
            command = [sys.executable, "-IB", script, info]
            env = {"PERSONOS_GOOGLE_DESKTOP_JSON": str(config)}
            config.write_text(json.dumps({"installed": client}))
            subprocess.run(command, env=env, check=True, timeout=10)
            self.assertEqual(plistlib.loads(info.read_bytes()), dict(
                original, PersonOSGoogleClientID=client["client_id"], PersonOSGoogleClientSecret="fictional"
            ))
            subprocess.run(command, env={}, check=True, timeout=10)
            self.assertEqual(plistlib.loads(info.read_bytes()), original)
            for invalid in ({"web": client}, {"installed": dict(client, client_id="bad.example.invalid")}):
                config.write_text(json.dumps(invalid))
                result = subprocess.run(command, env=env, capture_output=True, timeout=10)
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn(b"fictional", result.stdout + result.stderr)
                self.assertEqual(plistlib.loads(info.read_bytes()), original)


if __name__ == "__main__":
    unittest.main()
