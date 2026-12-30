"""Synthetic failure cases for the reviewed Taskwarrior worker. No external dependencies."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parent
ID = "taskwarrior-done"


class ExportTest(unittest.TestCase):
    def setUp(self):
        work = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        for relative in (f"connectors/{ID}/collect.py", "shared/publish.py"):
            shutil.copyfile(ROOT / relative, work / Path(relative).name)
        self.script = work / "collect.py"
        self.input = work / "tasks.json"
        self.output = work / "output"
        self.output.mkdir()
        self.done, self.pending = json.loads((ROOT / f"fixtures/{ID}/input.json").read_bytes())

    def run_worker(self, *, success=False):
        job = dict(id=ID, account="demo", input=str(self.input), output=str(self.output))
        result = subprocess.run([sys.executable, "-IB", self.script], input=json.dumps(job).encode(),
                                env=dict(HOME=str(self.script.parent), PATH=os.defpath), cwd=self.output,
                                capture_output=True, timeout=10)
        self.assertEqual(result.returncode, 0 if success else 1)
        self.assertEqual(result.stdout, b"")
        self.assertEqual(result.stderr, b"" if success else
                         b"Check the selected Taskwarrior JSON export and the output folder.\n")
        self.assertEqual(list(self.output.iterdir()), [])

    def test_empty_selection_is_successful(self):
        for records in ([], [self.pending, dict(self.done, status="deleted")]):
            self.input.write_text(json.dumps(records))
            self.run_worker(success=True)

    def test_bad_completion_never_publishes_the_good_prefix(self):
        other = dict(self.done, uuid=self.pending["uuid"])
        for bad in (dict(self.done, uuid=self.done["uuid"].upper()), dict(other, uuid=""),
                    dict(other, end="20260230T090000Z"), dict(other, description=None)):
            with self.subTest(field=bad):
                self.input.write_text(json.dumps([self.done, bad]))
                self.run_worker()

    def test_repeated_fields_and_oversize_export(self):
        self.input.write_text('[{"status":"completed","status":"pending"}]')
        self.run_worker()
        with self.input.open("wb") as stream:
            stream.truncate(8 * 1024 * 1024 + 1)
        self.run_worker()

    def test_no_links(self):
        target = self.input.with_name("other.json")
        target.write_text(json.dumps([self.done]))
        self.input.symlink_to(target)
        self.run_worker()
        self.input.unlink()
        self.input.hardlink_to(target)
        self.run_worker()


if __name__ == "__main__":
    unittest.main()
