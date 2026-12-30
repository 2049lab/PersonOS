"""Exercise an isolated owner worker with fake inventory and no remote transport."""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import threading
import unittest
from copy import deepcopy
from contextlib import ExitStack, nullcontext
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

from test_session_memory import Model, item, msg, worker


class WorkerChecks(unittest.TestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        self.folder = Path(stack.enter_context(tempfile.TemporaryDirectory()))
        stack.enter_context(patch.object(worker, "FOLDER", self.folder))
        stack.enter_context(patch.object(worker, "SUPPORT", self.folder / "support"))
        stack.enter_context(patch.object(worker, "ARCHIVE", self.folder / "archive"))
        stack.enter_context(patch.object(worker.maas, "ROUTE", self.folder / "missing.json"))
        stack.enter_context(patch.object(worker.maas, "CONFIG", self.folder / "missing-config.json"))
        self.batch = stack.enter_context(patch.object(worker.maas, "Batch"))
        self.db = worker.open_db(self.folder)
        stack.callback(self.db.close)
        self.rows = {}
        self.inventory = worker.Inventory("ok", {}, set(), {})
        stack.enter_context(patch.object(worker, "state", side_effect=lambda *_: self.inventory))
        stack.enter_context(patch.object(worker, "snapshot", side_effect=self.snapshot))
        self.add("a")

    def add(self, key, version=1, day=2):
        row = item([msg(1, "以后决定使用蓝色方案。", day=day)], version, key)
        self.rows[row["external_id"]] = row
        self.inventory.versions[row["item_id"]] = (version, "app", 0, row["external_id"])

    def snapshot(self, archive, disabled, required):
        self.assertEqual(archive, worker.ARCHIVE)
        return [self.rows[key] for key in required]

    def enable(self):
        for name in ("timeline.enabled", "l3.enabled"):
            (self.folder / name).touch(mode=0o600)

    def complete(self):
        jobs = worker.reconcile(
            self.db, self.rows.values(), self.inventory.devices,
            worker.digest([self.inventory.stamp, "test"]), "test", lambda: True,
            access=self.inventory.access, for_timeline=True,
        )
        for job in jobs:
            worker.finish(self.db, job, Model(), lambda: True)

    def test_l3_alternates_new_and_old_without_duplicate_dispatch(self):
        newest = list(range(21))
        ordered = worker.changes.fair(newest)
        self.assertEqual(ordered[0], 0)
        self.assertIn(20, ordered[:4])
        self.assertEqual(sorted(ordered), newest)

    def test_managed_directories_are_an_explicit_pair(self):
        source = "import sys; sys.path.insert(0, sys.argv[1]); import worker; print(worker.FOLDER,worker.ARCHIVE)"
        env = dict(os.environ, HOME=str(self.folder), PERSONOS_SESSION_SUPPORT=str(worker.SUPPORT),
                   PERSONOS_SESSION_ARCHIVE=str(worker.ARCHIVE))
        actual = subprocess.check_output(
            [sys.executable, "-IB", "-c", source, str(worker.HERE)], text=True, env=env,
        )
        self.assertEqual(actual.strip(), f"{worker.SUPPORT / 'TiMem/sessions'} {worker.ARCHIVE}")

    def test_no_binding_never_queues_or_sends_and_revocation_still_cleans(self):
        self.enable()
        for command in ("index", "run", "status"):
            result = worker.main(command)
            self.assertFalse(result["model_bound"])
            self.assertFalse(result["model_available"])
            self.assertIsNone(result["model"])
            self.assertEqual(result["l1_sessions"], 1)
            self.assertEqual(result["l1_only"], 1)
            self.assertEqual(result["coverage"]["sessions"], 1)
            self.assertEqual(result["parts"], 0)
        self.assertEqual(worker.query(self.db, "l1", None)["ai_all"]["rows"], 1)
        self.assertFalse(worker.query(self.db, "l2", None))
        self.inventory = worker.Inventory("paused", {}, {"agents"}, {})
        self.assertEqual(worker.main("index"), {"state": "paused"})
        self.assertFalse(worker.stats(self.db)["sessions"])
        self.assertFalse(worker.features.read(self.db, None))
        self.batch.assert_not_called()

    def test_first_status_does_not_need_a_route_or_expose_an_old_grant(self):
        status = worker.main("status")
        self.assertFalse(status["model_bound"])
        self.assertEqual(status["l1_sessions"], 0)
        self.assertEqual(status["pending"], 0)
        self.complete()
        self.inventory.access = "changed"
        self.assertEqual(worker.main("status")["state"], "refreshing")
        self.batch.assert_not_called()

    def test_routes_can_disappear_without_relabeling_valid_jobs(self):
        self.complete()
        original = self.db.execute("select recipe,reading from sessions").fetchone()
        ready = self.db.execute("select * from parts").fetchall()
        self.add("b")
        self.inventory.access = "new-grants"
        worker.tick(self.db, 10)
        self.assertEqual(self.db.execute("select recipe,reading from sessions where id='a'").fetchone(), original)
        self.assertEqual(self.db.execute("select * from parts").fetchall(), ready)
        self.assertFalse(worker.query(self.db, "l2", None))
        self.assertEqual(worker.query(self.db, "status", None)["l1_only"], 1)
        with patch.object(worker.maas, "version", return_value="test"):
            worker.tick(self.db, 0)
            self.assertEqual(len(worker.query(self.db, "l2", None)), 1)
            self.assertEqual(worker.stats(self.db)["pending"], 1)
        self.add("a", version=2)
        worker.tick(self.db, 10)
        self.assertFalse(self.db.execute("select 1 from parts where id='a'").fetchone())
        self.batch.assert_not_called()

    def test_timeline_keeps_verified_sessions_while_another_changes(self):
        self.enable()
        self.add("b")
        self.complete()
        self.add("b", version=2)
        with patch.object(worker.maas, "version", return_value="test"):
            worker.update_timeline(self.db)
            path = self.folder / "timeline.js"
            rows = json.loads(path.read_text().split("=", 1)[1].strip(";\n"))["sessions"]
            self.assertEqual([r["id"] for r in rows], [worker.lookup(self.db, "a")["id"]])
            self.inventory.devices["a"] = ["changed-origin"]
            worker.update_timeline(self.db)
            self.assertNotIn("蓝色方案", path.read_text())
        self.batch.assert_not_called()

    def test_changes_filter_before_limit_and_never_send_stale_origins(self):
        self.enable()
        self.add("b", day=4)
        self.complete()
        self.inventory.devices["b"] = ["different"]
        with (
            patch.object(worker.maas, "version", return_value="test"),
            patch.object(worker.maas, "available", return_value=True),
        ):
            send = self.batch.return_value.__enter__.return_value.generate
            send.return_value = '{"events":[]}'
            worker.update_changes(self.db)
            self.assertEqual({c.args[0] for c in send.call_args_list}, {"a"})

    def test_timeline_automatically_retries_with_the_still_valid_subset(self):
        self.enable()
        self.add("b")
        self.complete()
        original = worker.timeline.write
        calls = []
        def append_while_writing(*args, **kwargs):
            calls.append(args[0])
            if len(calls) == 1:
                self.inventory = deepcopy(self.inventory)
                self.add("b", version=2)
            return original(*args, **kwargs)
        with (
            patch.object(worker.maas, "version", return_value="test"),
            patch.object(worker.timeline, "write", side_effect=append_while_writing),
        ):
            worker.update_timeline(self.db)
            path = self.folder / "timeline.js"
            self.assertEqual(calls, [path, path])
            self.assertIn(worker.lookup(self.db, "a")["id"], path.read_text())
            self.assertNotIn(worker.lookup(self.db, "b")["id"], path.read_text())

    def test_l3_rejects_in_flight_response_if_permission_disappears(self):
        self.enable()
        self.complete()
        allowed = True
        def send(key, size, prompt, current):
            nonlocal allowed
            self.assertTrue(current())
            allowed = False
            row = dict(topic="蓝色计划", kind="决定", title="决定采用蓝色方案",
                       summary="以后决定先使用蓝色候选方案。", refs=["U1"])
            return json.dumps(dict(events=[row]))
        with (
            patch.object(worker.maas, "version", return_value="test"),
            patch.object(worker.maas, "available", return_value=True),
            patch.object(worker.maas, "current", side_effect=lambda stage: allowed),
        ):
            generate = self.batch.return_value.__enter__.return_value.generate
            generate.side_effect = send
            worker.update_changes(self.db)
            self.assertEqual(generate.call_count, 1)
            self.assertEqual(worker.changes.status(self.db), {"pending": 1})
            self.assertFalse(worker.changes.report(self.db)["events"])

    def test_history_filter_precedes_dispatch_limit_and_status(self):
        self.enable()
        for i in range(170):
            self.add(str(i), day=4)
        self.add("new", day=3)
        with (
            patch.object(worker.maas, "version", return_value="test"),
            patch.object(worker.maas, "available", return_value=True),
            patch.object(worker.maas, "permitted", side_effect=lambda key, *_: key == "new"),
        ):
            self.assertEqual(worker.main("index")["pending"], 1)
            self.batch.assert_not_called()
            self.assertEqual(worker.plan(self.db, self.inventory, "test", False)[1], ["extnew"])
            calls = []
            def generate(key, count, prompt, current):
                self.assertTrue(current())
                calls.append(key)
                return Model().generate("") if "summary_refs" in prompt else '{"events":[]}'
            self.batch.return_value = nullcontext(SimpleNamespace(stopped=threading.Event(), generate=generate))
            result = worker.main("run")
            self.assertEqual(calls, ["new", "new", "new"])
            self.assertEqual(result["pending"], 0)
            self.assertEqual(result["l2_sessions"], 1)

    def test_late_reply_after_origin_or_grant_changes_is_not_published(self):
        jobs = worker.reconcile(self.db, self.rows.values(), {}, "scope", "test", lambda: True)
        before = self.inventory
        for change in ("origin", "grant", "unrelated"):
            self.inventory = before
            granted = True
            def generate(key, count, prompt, current):
                nonlocal granted
                self.assertTrue(current())
                granted = change != "grant"
                self.inventory = worker.Inventory(
                    "ok", {"a": ["other"]} if change == "origin" else {}, set(),
                    dict(before.versions, itb=(3, "app", 0, "extb")),
                )
                return Model().generate("")
            self.batch.return_value = nullcontext(SimpleNamespace(stopped=threading.Event(), generate=generate))
            with patch.object(worker.maas, "current", side_effect=lambda stage: granted):
                self.assertEqual(worker.run_batch(self.db, jobs, before, 5), change == "unrelated")

    def test_partial_timeline_preserves_other_verified_changes(self):
        self.enable()
        self.add("b")
        self.complete()
        with (
            patch.object(worker.maas, "version", return_value="test"),
            patch.object(worker.maas, "available", return_value=True),
        ):
            def send(key, *args):
                row = dict(topic="蓝色计划", kind="决定", title="决定采用蓝色方案" + key,
                           summary="以后决定先使用蓝色候选方案。", refs=["U1"])
                return json.dumps(dict(events=[row]))
            self.batch.return_value.__enter__.return_value.generate.side_effect = send
            worker.update_changes(self.db)
            self.add("b", version=2)
            worker.update_timeline(self.db)
            published = (self.folder / "changes.js").read_text()
            self.assertIn("决定采用蓝色方案a", published)
            self.assertNotIn("决定采用蓝色方案b", published)

    def test_changes_recheck_the_final_scope_without_a_second_model_request(self):
        self.enable()
        self.add("b", day=3)
        self.complete()
        original = worker.timeline.write
        writes = []
        def edit(*args, **kwargs):
            writes.append(args[0])
            if len(writes) == 1:
                self.inventory = deepcopy(self.inventory)
                self.add("b", version=2)
            return original(*args, **kwargs)
        def send(key, size, prompt, current):
            row = dict(topic="蓝色计划", kind="决定", title="决定采用蓝色方案" + key,
                       summary="以后决定先使用蓝色候选方案。", refs=["U1"])
            return json.dumps(dict(events=[row]))
        with (
            patch.object(worker.maas, "version", return_value="test"),
            patch.object(worker.maas, "available", return_value=True),
            patch.object(worker.timeline, "write", side_effect=edit),
        ):
            generate = self.batch.return_value.__enter__.return_value.generate
            generate.side_effect = send
            worker.update_changes(self.db)
            path = self.folder / "changes.js"
            self.assertEqual(writes, [path, path])
            self.assertEqual(self.batch.call_count, 1)
            self.assertIn("决定采用蓝色方案a", path.read_text())
            self.assertNotIn("决定采用蓝色方案b", path.read_text())

    def test_run_publishes_and_advances_l3_before_draining_l2(self):
        sequence = []
        def advance(*_):
            sequence.append("l2")
            return sequence.count("l2") < 3
        def publish(*_, prepare_only=False):
            if not prepare_only:
                sequence.append("publish")
        with (
            patch.object(worker, "tick", side_effect=advance),
            patch.object(worker, "update_timeline", side_effect=publish),
            patch.object(worker, "update_changes", side_effect=lambda *a, **kw: sequence.append("l3")),
            patch.object(worker, "query", return_value={}),
        ):
            worker.main("run")
        self.assertEqual(sequence[:3], ["l2", "publish", "l3"])
        self.assertEqual(sequence.count("l2"), 3)
