"""The visible day and its counts must be authorized by the same connector scope."""
from __future__ import annotations

import sqlite3
import sys
import tempfile
import unittest
from contextlib import closing
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))
import timeline_connectors as timeline


class TimelineConnectorTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name).resolve()
        self.root = self.base / "WeChat"
        pin = "c" * 64
        folder = self.root / pin
        folder.mkdir(parents=True)
        self.token = self.root / "enabled"
        self.token.write_text(pin)
        (self.root / "connected").write_text(pin)
        self.db = folder / "progress.sqlite3"
        with closing(sqlite3.connect(self.db)) as db:
            db.executescript("""
                CREATE TABLE messages(chat,mid,sent,sender,body);
                CREATE TABLE eligible(id,title);
                INSERT INTO eligible VALUES('a','Fiction');
                INSERT INTO messages VALUES
                  ('a','1',86399999,'Sam','Yesterday'),
                  ('a','2',86400000,'Sam','Today'),
                  ('a','3',86401234,'Sam','Later'),
                  ('a','4',172800000,'Sam','Tomorrow'),
                  ('b','5',86401000,'Sam','Hidden');
            """)

    def test_minutes_and_exclusive_day_boundary(self):
        points = timeline.read(self.base)
        self.assertEqual([p["count"] for p in points], [1, 2, 1])
        self.assertTrue(all(set(p) == {"source", "at", "count"} for p in points))
        items = timeline.read(self.base, "微信", (86400, 172800))
        self.assertEqual([row["date"] for row in items], [86401.234, 86400])
        self.assertEqual(len({row["id"] for row in items}), 2)

    def test_revocation_during_read(self):
        project = timeline.project

        def revoke(*args):
            rows = project(*args)
            self.token.unlink()
            return rows

        with patch.object(timeline, "project", revoke):
            self.assertEqual(timeline.read(self.base), [])
        self.assertEqual(timeline.read(self.base, "微信", (86400, 172800)), [])

    def test_removed_chat_and_changed_account(self):
        with closing(sqlite3.connect(self.db)) as db:
            db.execute("DELETE FROM eligible")
            db.commit()
        self.assertEqual(timeline.read(self.base), [])
        (self.root / "connected").write_text("a" * 64)
        self.assertIsNone(timeline.scope(self.base, "微信"))


if __name__ == "__main__":
    unittest.main()
