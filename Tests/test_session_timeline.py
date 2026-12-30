"""Exercise the private, incremental timeline projection with fictional sessions."""

import json
from datetime import datetime
import tempfile
import unittest
from pathlib import Path

from test_session_memory import Model, item, msg, worker

timeline = worker.timeline


class Timeline(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.path = self.root / "timeline.js"
        self.db = worker.open_db(self.root)
        self.addCleanup(self.db.close)

    def render(self, rows, complete=True, current=True):
        jobs = worker.reconcile(self.db, rows, {}, "scope", "test", lambda: True)
        if complete:
            for job in jobs:
                worker.finish(self.db, job, Model(), lambda: True)
        timeline.publish(
            self.db, self.path, "scope", rows, worker.lookup, lambda: current
        )

    def data(self):
        return json.loads(self.path.read_text().split("=", 1)[1].rstrip(";\n"))

    def test_order_privacy_and_evidence(self):
        a = msg(1, "蓝色候选", day=3)
        b = msg(2, "密码不能写入", day=1)
        self.render([item([a, b, a])])
        self.assertEqual(self.path.stat().st_mode & 0o777, 0o600)
        (x,) = self.data()["sessions"]
        self.assertEqual([r[0][:10] for r in x["turns"]], ["2026-02-01", "2026-02-03"])
        self.assertNotIn("密码", self.path.read_text())
        self.assertNotIn("item_version", x)
        self.assertNotIn("devices", x)
        self.assertEqual(x["evidence"]["U1"], "蓝色候选")
        self.assertEqual(x["turns"][1][1], "U1")

    def test_turn_and_summary_keep_the_instant_across_timezones(self):
        message = dict(msg(1, "蓝色候选"), at="2025-11-02T01:30:00-04:00")
        later = dict(msg(2, "绿色候选"), at="2025-11-02T01:30:00-05:00")
        self.render([item([message, later])])
        row, = self.data()["sessions"]
        early, late = [datetime.fromisoformat(turn[0]) for turn in row["turns"]]
        self.assertIsNotNone(early.tzinfo)
        self.assertEqual(late.timestamp() - early.timestamp(), 3600)
        self.assertEqual(early, datetime.fromisoformat(row["times"]["U1"]))

    def test_pending_late_edit_and_removal(self):
        rows = [item([msg(1, "蓝色候选")])]
        self.render(rows, complete=False)
        self.assertNotIn("summary", self.data()["sessions"][0])
        self.render(rows)
        self.assertIn("summary", self.data()["sessions"][0])
        self.render([item([msg(1, "改到早一天", day=1)], version=2)])
        self.assertEqual(self.data()["sessions"][0]["turns"][0][0][:10], "2026-02-01")
        self.render([])
        self.assertEqual(self.data()["sessions"], [])

    def test_no_publish_after_access_change(self):
        self.render([item([msg(1, "蓝色候选")])], current=False)
        self.assertFalse(self.path.exists())
