"""Private incremental change extraction using fictional sessions and a stub model."""

from __future__ import annotations

import json
import tempfile
import unittest
from pathlib import Path

from test_session_memory import Model, item, msg, worker

changes = worker.changes


class ChangeTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name)
        self.db = worker.open_db(self.folder)
        self.addCleanup(self.db.close)
        self.turns = [
            msg(1, "以后只在本机做搜索，去掉问答页面。"),
            msg(2, "已提交", "assistant"),
        ]
        self.event = dict(
            topic="本机检索",
            kind="决定",
            title="决定移除问答页面",
            summary="要求以后只在本机进行检索，去掉问答页面。",
            refs=["U1"],
        )
        self.calls = 0

    def sync(self, rows):
        for job in worker.reconcile(
            self.db, rows, {}, "test", "mock", lambda: True, for_timeline=True
        ):
            worker.finish(self.db, job, Model(), lambda: True)

    def run_change(self, live=lambda *_: True, generate=True):
        def call(key, size, prompt, current):
            self.calls += 1
            return json.dumps(dict(events=[self.event]))

        changes.refresh(
            self.db, worker.lookup, "mock", live, call if generate else None
        )
        return changes.report(self.db)

    def test_incremental_replace_and_withdrawal(self):
        self.sync([item(self.turns)])
        first = self.run_change()
        self.assertEqual(len(first["events"]), 1)
        self.assertEqual(first, self.run_change())
        self.assertEqual(self.calls, 1)
        self.sync(
            [item([msg(1, "以后只在办公室做搜索，取消问答页面。", day=1)], version=2)]
        )
        self.assertEqual(self.run_change(generate=False)["events"], [])
        self.assertEqual(
            self.run_change()["events"][0]["refs"][0][1][:10], "2026-02-01"
        )
        self.assertEqual(self.calls, 2)
        self.sync([])
        self.assertFalse(self.run_change()["events"])

    def test_bad_citation_or_stale_access(self):
        self.sync([item(self.turns)])
        self.assertFalse(self.run_change(lambda *_: False)["events"])
        self.event["refs"] = ["U2"]
        self.assertFalse(self.run_change()["events"])

    def test_automation_and_duplicate_input(self):
        self.sync([item([msg(1, "Automation: 每日定时执行，之后只在本机做搜索。")])])
        self.assertFalse(self.run_change()["events"])
        self.assertEqual(self.calls, 0)
        self.sync([item(self.turns, version=2), item(self.turns, key="b")])
        self.assertEqual(len(self.run_change()["events"]), 1)

    def test_long_discussion_and_chronological_evidence(self):
        earlier = ["2026-02-01 13:01:03", "U7", "以后移除本机的搜索功能。"]
        later = ["2026-02-04 15:15:30", "U3", "重新考虑过，以后只在本机做搜索。"]
        answer = json.dumps(
            {
                "events": [
                    dict(self.event, refs=["A1"]),
                    dict(self.event, refs=["U3", "U7"]),
                ]
            }
        )
        changes_out = changes.checked(answer, "fake", [later, earlier])
        self.assertEqual([r[2] for r in changes_out[0]["refs"]], ["U7", "U3"])

    def test_delayed_session_is_inserted_by_evidence_without_resending_history(self):
        current = item(self.turns)
        self.sync([current])
        prior = self.run_change()["events"][0]
        delayed = item([msg(1, "以后先把本机检索做好，暂缓问答。", day=1)], key="b")
        self.sync([current, delayed])
        result = self.run_change()
        self.assertEqual(result["events"][-1], prior)
        self.assertEqual(len(result["events"]), 2)
        self.assertEqual(self.calls, 2)
        self.sync([delayed, current])
        self.assertEqual(self.run_change(), result)
        self.assertEqual(self.calls, 2)

    def test_login_export_obeys_policy_and_uses_only_new_evidence(self):
        from unittest.mock import patch

        self.sync([item(self.turns)])
        inventory = worker.Inventory("ok", {}, set(), {"ita": (1, "app", 0, "exta")})
        enabled = self.folder / "l3.enabled"
        export = self.folder / "changes.js"
        (self.folder / "timeline.enabled").touch()
        enabled.touch()
        with self.db:
            self.db.execute("insert into authority values(1,'ok')")
        with (
            patch.object(worker, "FOLDER", self.folder),
            patch.object(worker, "state", return_value=inventory),
            patch.object(worker.maas, "available", return_value=True),
            patch.object(worker.maas, "version", return_value="mock"),
            patch.object(worker.maas, "Batch") as batch,
        ):
            generate = batch.return_value.__enter__.return_value.generate
            path = dict(self.event, kind="project", stage="决定", next="", background="")
            generate.side_effect = [json.dumps(dict(events=[entry])) for entry in (self.event, path)] + [
                '{"relations":[],"methods":[]}'
            ]
            worker.update_changes(self.db)
            self.assertEqual(batch.call_args.kwargs["stage"], "L3")
            self.assertNotIn("已提交", generate.call_args.args[2])
            self.assertEqual(export.stat().st_mode & 0o777, 0o600)
            self.assertIn("window.personosChanges=", export.read_text())
            self.assertIn("ai-", export.read_text())
            self.assertIn("path-", export.read_text())
            self.assertEqual(worker.project_paths.status(self.db), {"done": 1})
            worker.update_changes(self.db)
            self.assertEqual(generate.call_count, 3)
            inventory.versions["ita"] = (2, "app", 1, "exta")
            worker.update_changes(self.db)
            self.assertNotIn("ai-", export.read_text())
            self.assertNotIn("path-", export.read_text())
            enabled.unlink()
            worker.update_timeline(self.db, prepare_only=True)
            self.assertFalse(export.exists())
            self.assertFalse(changes.status(self.db))
            self.assertFalse(worker.project_paths.status(self.db))
            self.assertFalse(worker.project_structure.status(self.db))

    def test_unsafe_or_unattributable_choices_never_survive(self):
        self.sync([item(self.turns)])
        self.event["summary"] = "请核对一下这个手机号，或者提供这个验证码。"
        for _ in range(3):
            self.assertFalse(self.run_change()["events"])
            with self.db:
                self.db.execute("update session_changes set retry=0")
        self.assertEqual(self.run_change()["counts"], {"invalid": 1})
        self.assertEqual(self.calls, 3)
