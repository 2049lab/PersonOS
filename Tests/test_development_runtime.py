"""Development builds must leave installed readers and their environment alone."""
from __future__ import annotations

import os
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


class DevelopmentRuntime(unittest.TestCase):
    def test_missing_build_python_never_repairs_the_running_worker(self):
        with tempfile.TemporaryDirectory() as directory:
            home = Path(directory)
            contents = home / "Desktop.app/Contents"
            (contents / "Resources").mkdir(parents=True)
            active = home / "Library/Application Support/PersonOS/Runtime/kristal-0.2.3"
            (active / "bin").mkdir(parents=True)
            worker = active / "bin/python"
            worker.write_text('#!/bin/sh\ntouch "$HOME/touched-worker"\nexit 70\n')
            worker.chmod(0o700)
            tools = home / "tools"
            tools.mkdir()
            compiler = tools / "python3.11"
            compiler.write_text('#!/bin/sh\ntouch "$HOME/requested-python"\nexit 71\n')
            compiler.chmod(0o700)
            result = subprocess.run(
                ["bash", "Scripts/prepare-kristal.sh", contents], cwd=ROOT,
                env={"HOME": str(home), "PATH": f"{tools}:{os.defpath}"},
                capture_output=True, text=True, timeout=15,
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertFalse((home / "touched-worker").exists(), "Build attempted to provision the active worker")
            self.assertTrue((home / "requested-python").exists(), result.stderr)
            self.assertFalse((contents / "Resources/Runtime/Archive").exists())


if __name__ == "__main__":
    unittest.main()
