"""Check the local packaging boundary without access to a private checkout."""
import json
import os
import sys
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "Scripts/prepare-private-hub.sh"
WORKERS = {"hi_sync.py", "redoc_sync.py", "sync_catalog.py"}


class PrivateHubTests(unittest.TestCase):
    def setUp(self):
        root = TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.dest = Path(root.name) / "Test App/Resources/Kristal"
        self.dest.mkdir(parents=True)
        self.hub = Path(root.name) / "Local Hub"
        self.hub.mkdir()
        for name in ("hi", "redoc"):
            directory = self.hub / "connectors" / name
            directory.mkdir(parents=True)
            row = dict(format=1, kind="collector", collection=["scheduled"], id=name,
                       name=name, version="1.0.0", platforms=["macos"], capabilities=["sync"],
                       permissions=["local-client"], sources=[name])
            (directory / "connector.json").write_text(json.dumps(row))
        catalog = SCRIPT.parents[1] / "Hub/scripts/catalog.py"
        subprocess.run([sys.executable, "-IB", catalog, "--root", self.hub, "--write"],
                       capture_output=True, check=True, timeout=10)
        self.package = self.hub / "package.sh"
        self.package.write_text('''
for file in hi_sync.py redoc_sync.py sync_catalog.py extra.py; do
    echo fixture > "$1/$file"
done
''')
        self.host = self.dest / "wechat_sync.py"
        self.host.write_text("host")

    def stage(self, *, local=False, distribution=False, tests=False, success=True):
        env = dict(os.environ, PERSONOS_PRIVATE_HUB=str(self.hub) if local else "",
                   PERSONOS_DISTRIBUTION="1" if distribution else "0")
        run = subprocess.run(["/bin/bash", SCRIPT, self.dest] + (["--test-fixtures"] if tests else []), env=env, capture_output=True, timeout=10)
        self.assertEqual(run.returncode == 0, success, run.stderr)
        expected = WORKERS if local and tests and not distribution and success else set()
        self.assertEqual({p.name for p in self.dest.iterdir()}, expected | {self.host.name})
        self.assertEqual(self.host.read_text(), "host")

    def test_only_test_fixtures_may_bundle_workers(self):
        self.stage(local=True, tests=True)
        self.stage(local=True)
        self.stage()
        self.stage(local=True)
        self.package.write_text("exit 1\n")
        self.stage(local=True, distribution=True)
        self.stage(local=True, distribution=True, tests=True)
        self.stage(local=True)

    def test_stale_catalog_is_rejected_before_packaging(self):
        (self.hub / "index.json").write_text("{}")
        self.package.write_text('touch "$1/../../executed"\n')
        self.stage(local=True, tests=True, success=False)
        self.assertFalse((self.dest.parent / "executed").exists())

    def test_incomplete_checkout_is_not_a_public_fallback(self):
        self.package.unlink()
        self.stage(local=True, tests=True, success=False)
        self.package.write_text('echo fixture > "$1/hi_sync.py"\n')
        self.stage(local=True, tests=True, success=False)

    def test_reject_symlink_before_copying_any_worker(self):
        self.package.write_text(self.package.read_text() +
                                'rm "$1/sync_catalog.py"\nln -s "$1/hi_sync.py" "$1/sync_catalog.py"\n')
        self.stage(local=True, tests=True, success=False)


if __name__ == "__main__":
    unittest.main()
