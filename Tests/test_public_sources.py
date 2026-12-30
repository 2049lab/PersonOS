"""The public checkout should work without a contributor's machine or network."""

from __future__ import annotations

import runpy
import unittest
from pathlib import Path

checks = runpy.run_path(str(Path(__file__).with_name("checks.py")))


class PublicSources(unittest.TestCase):
    def test_public_examples_and_local_outputs(self):
        check = checks["check_public_source"]
        for path, content in [
            ("docs/setup.md", b"/Users/" + b"sampledev/work"),
            ("app/config.py", b"host = 'archive." + b"personal.ts.net'"),
            ("docs/examples.md", b"host = 'studio" + b".example.ts.net'"),
            ("Scripts/build.sh", b'root="$HOME/' + b'project/sample"'),
            ("config.json", b'{"endpoint": "https://server.' + b'internal/v1"}'),
            ("reports/.coverage", b"local output"),
            ("demo.bin", b"SQLite format 3\x00payload"),
        ]:
            with self.subTest(path=path), self.assertRaises(SystemExit):
                check(Path(path), content)

    def test_role_placeholders_and_valid_product_names(self):
        check = checks["check_public_source"]
        check(Path("docs/setup.md"), b"inbox.example.ts.net and LM Studio")
        check(Path("Mac/Policy.swift"), b'path != "/Users/Shared"')
        check(Path("Mac/Network.swift"), b'host.hasSuffix(".ts.net")')
        check(Path("docs/notes.md"), b"Use ~/Documents or localhost.")


if __name__ == "__main__":
    unittest.main()
