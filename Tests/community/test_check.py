"""Run against a second, freshly scaffolded Hub to catch example-specific assumptions."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
CLI = ROOT / "Hub/scripts/connector.py"
CHECK = ROOT / "Tests/community/check.py"
SLUG = "orchard-check"


class CheckTest(unittest.TestCase):
    def setUp(self):
        self.base = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        self.hub = self.base / "独立 hub"
        self.fixture = self.hub / "fixtures" / SLUG
        self.cli("init", self.hub, SLUG)

    def cli(self, *args):
        subprocess.run([sys.executable, "-IB", CLI, *args], cwd=self.base,
                       capture_output=True, check=True, timeout=15)

    def check(self, *args, succeeds=True):
        result = subprocess.run([sys.executable, "-IB", CHECK, "--hub", self.hub, "--id", SLUG, *args],
                                cwd=self.base, capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode == 0, succeeds, result.stdout + result.stderr)
        return result.stdout if succeeds else result.stderr

    def edit(self, **changes):
        row = json.loads((self.fixture / "input.json").read_bytes()) | changes
        (self.fixture / "updated.json").write_text(json.dumps(row))
        (self.fixture / "updated.posfeed").write_text(json.dumps([dict(row, source=SLUG, account="demo")]))

    @unittest.skipUnless(sys.platform == "darwin", "macOS temporary root")
    def test_macos_temp_alias(self):
        with tempfile.TemporaryDirectory(dir="/tmp") as folder:
            self.hub = Path(folder) / "trial"
            self.fixture = self.hub / "fixtures" / SLUG
            self.cli("init", self.hub, SLUG)
            self.edit(text="Move the seedlings.")
            self.assertIn("changed 1", self.check("--trust-worker"))

    def test_preview_runs_no_package_code(self):
        marker = self.base / "worker-started"
        script = self.hub / "connectors" / SLUG / "collect.py"
        script.write_text(f"from pathlib import Path\nPath({str(marker)!r}).touch()\n")
        self.cli("update", self.hub)
        self.assertIn("Stopped before installation", self.check())
        self.assertFalse(marker.exists())
        self.assertFalse((self.hub / "dist").exists())

    def test_other_collector_and_changed_id(self):
        self.edit(text="Water mint.")
        self.assertIn("changed 1", self.check("--trust-worker"))
        self.edit(text="Water mint.", id="new-id")
        self.assertIn("preserving its source", self.check("--trust-worker", succeeds=False))

    def test_wrong_upgrade_and_linked_fixture(self):
        self.edit(text="Water mint.")
        self.cli("pack", self.hub, SLUG)
        same = self.hub / "dist" / f"{SLUG}-0.1.0.zip"
        self.assertIn("Choose a different ZIP", self.check("--trust-worker", "--upgrade-zip", same, succeeds=False))
        edit = self.fixture / "updated.json"
        edit.unlink()
        edit.symlink_to(self.fixture / "input.json")
        self.assertIn("unlinked synthetic", self.check("--trust-worker", succeeds=False))


if __name__ == "__main__":
    unittest.main()
