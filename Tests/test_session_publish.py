"""Observe the same files as the desktop between synthetic L3 requests."""

import json
import tempfile
import unittest
from contextlib import closing
from pathlib import Path
from unittest.mock import patch

from test_session_memory import Model, item, msg, worker


class PublicationChecks(unittest.TestCase):
    def setUp(self):
        self.folder = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.output = self.folder / "changes.js"
        for name in ("timeline.enabled", "l3.enabled"):
            (self.folder / name).touch(mode=0o600)
        self.db = self.enterContext(closing(worker.open_db(self.folder)))
        self.inventory = worker.Inventory("ok", {}, set(), {"ita": (1, "app", 0, "exta")})
        self.enterContext(patch.object(worker, "FOLDER", self.folder))
        self.enterContext(patch.object(worker, "SUPPORT", self.folder))
        self.enterContext(patch.object(worker, "ARCHIVE", self.folder))
        self.enterContext(patch.object(worker, "state", side_effect=lambda *_: self.inventory))
        self.enterContext(patch.object(worker.maas, "version", return_value="test"))
        self.enterContext(patch.object(worker.maas, "available", return_value=True))
        batch = self.enterContext(patch.object(worker.maas, "Batch"))
        batch.return_value.__enter__.return_value.generate.side_effect = self.generate
        self.writes = self.enterContext(patch.object(worker.timeline, "write", wraps=worker.timeline.write))
        self.sent = []
        self.paused = False
        self.stop = None
        self.empty = False
        row = item([msg(1, "我决定把海岸摄影改为拍摄灯塔，目标是记录海岸变化。"),
                    msg(2, "海岸摄影又名灯塔计划。调研时先收集样片再比较构图。")])
        jobs = worker.reconcile(self.db, [row], {}, worker.digest([self.inventory.stamp, "test"]),
                                "test", lambda: True, access="ok", for_timeline=True)
        for job in jobs:
            worker.finish(self.db, job, Model(), lambda: True)

    def visible(self):
        if not self.output.exists():
            return None
        self.assertEqual(self.output.stat().st_mode & 0o777, 0o600)
        data = json.loads(self.output.read_text().split("window.personosChanges=")[1].strip(";\n"))
        return tuple(len(data[key]) for key in ("events", "perspectives", "methods", "relations"))

    def generate(self, key, size, prompt, current):
        self.assertTrue(current())
        change = dict(topic="海岸摄影", kind="决定", title="决定改拍灯塔",
                      summary="海岸摄影决定改为拍摄灯塔。", refs=["U1"])
        if prompt.startswith(worker.changes.PROMPT):
            stage = "changes"
            reply = dict(events=[change])
        elif prompt.startswith(worker.project_paths.PROMPT):
            stage = "paths"
            project = dict(change, kind="project", stage="决定", background="", next="")
            goal = dict(project, kind="goal", topic="记录海岸变化", stage="目标",
                        title="记录海岸变化", summary="目的是记录海岸变化。")
            reply = dict(events=[project, goal])
        elif prompt.startswith(worker.project_structure.PROMPT):
            stage = "structure"
            method = dict(title="样片构图调研", purpose="比较不同构图", topic="海岸摄影",
                          steps=["收集样片", "比较构图"], checks=[], refs=["U2"])
            reply = dict(methods=[method], relations=[])
        else:
            self.assertTrue(prompt.startswith(worker.project_structure.PAIR))
            stage = "assignments"
            reply = dict(links=[dict(project="P1", goal="G1", reason="拍摄灯塔是为了记录海岸变化。")],
                         aliases=[])
        self.sent.append((stage, self.visible()))
        if stage == self.stop:
            self.paused = True
        return worker.encode(dict.fromkeys(reply, []) if self.empty else reply)

    def refresh(self):
        with worker.progress.track(self.folder, lambda: self.paused):
            worker.update_changes(self.db)

    def test_output_is_available_before_each_following_stage(self):
        with patch.object(worker.changes, "report", wraps=worker.changes.report) as report:
            self.refresh()
        self.assertEqual(self.sent, [
            ("changes", None), ("paths", (1, 0, 0, 0)),
            ("structure", (1, 2, 0, 0)), ("assignments", (1, 2, 1, 0)),
        ])
        self.assertEqual(self.visible(), (1, 2, 1, 1))
        self.assertEqual(report.call_count, 1)
        self.assertEqual(self.writes.call_count, 4)
        self.refresh()
        self.assertEqual(len(self.sent), 4)
        self.assertEqual(self.writes.call_count, 4)

    def test_empty_stages_do_not_generate_intermediate_files(self):
        self.empty = True
        with patch.object(worker, "publish_changes", wraps=worker.publish_changes) as publish:
            self.refresh()
        self.assertEqual(publish.call_count, 1)
        self.assertEqual(self.writes.call_count, 1)
        self.assertEqual(self.visible(), (0, 0, 0, 0))
        self.refresh()
        self.assertEqual(self.writes.call_count, 1)

    def test_early_projection_does_not_republish_a_superseded_path(self):
        self.refresh()
        self.sent.clear()
        with self.db:
            self.db.execute("delete from session_changes")
            self.db.execute("update session_paths set stamp='superseded'")
        self.refresh()
        self.assertEqual(self.sent[1], ("paths", (1, 0, 0, 0)))
        self.assertEqual(self.visible(), (1, 2, 1, 1))

    def test_revocation_removes_the_early_projection(self):
        generate = self.generate
        def revoke(key, size, prompt, current):
            reply = generate(key, size, prompt, current)
            if self.sent[-1][0] == "paths":
                self.inventory = worker.Inventory("paused", {}, {"agents"}, {})
            return reply
        with patch.object(worker.maas, "Batch") as batch:
            batch.return_value.__enter__.return_value.generate.side_effect = revoke
            self.refresh()
        self.assertEqual(self.sent, [("changes", None), ("paths", (1, 0, 0, 0))])
        self.assertFalse(self.output.exists())

    def test_pause_flushes_in_flight_work_then_resumes_only_unfinished_stages(self):
        self.stop = "paths"
        self.refresh()
        self.assertEqual(self.visible(), (1, 2, 0, 0))
        self.assertEqual(self.sent, [("changes", None), ("paths", (1, 0, 0, 0))])
        self.assertEqual(self.writes.call_count, 2)
        self.paused = False
        self.refresh()
        self.assertEqual([s for s, _ in self.sent], ["changes", "paths", "structure", "assignments"])
        self.assertEqual(self.visible(), (1, 2, 1, 1))

    def test_source_edit_at_retained_projection_invalidates_earlier_results(self):
        generate = self.generate
        def edit(key, size, prompt, current):
            reply = generate(key, size, prompt, current)
            if self.sent[-1][0] == "structure":
                self.inventory = worker.Inventory("ok", {}, set(), {"ita": (2, "app", 0, "exta")})
            return reply
        with patch.object(worker.maas, "Batch") as batch:
            batch.return_value.__enter__.return_value.generate.side_effect = edit
            self.refresh()
        self.assertEqual(self.sent[-1], ("structure", (1, 2, 0, 0)))
        self.assertEqual(self.visible(), (0, 0, 0, 0))
