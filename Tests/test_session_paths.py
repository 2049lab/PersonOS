"""Fictional project histories processed by the existing session worker."""

import json
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import patch

from test_session_memory import Model, item, msg, worker
import project_paths as paths

V1 = "c5a8cf8ba845fc18174f733ce6f2157ba5c2dac443eadef55179f35c9c719960"


class PathTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name)
        self.db = worker.open_db(self.folder)
        self.addCleanup(self.db.close)
        self.calls = 0
        self.event = dict(kind="project", topic="海岸摄影", stage="决定",
                          title="改为拍摄灯塔", summary="海岸摄影计划改为拍摄灯塔。",
                          background="", next="", refs=["U1"])

    def sync(self, *rows):
        for job in worker.reconcile(self.db, rows, {}, "test", "mock", lambda: True, for_timeline=True):
            worker.finish(self.db, job, Model(), lambda: True)

    def read(self, live=lambda _: True):
        def call(key, count, prompt, current):
            self.assertTrue(current())
            self.calls += 1
            return json.dumps(dict(events=[self.event]))
        paths.refresh(self.db, "mock", live, call)
        return paths.report(self.db, None)

    def inputs(self):
        return {key: ("mock", *args) for key, *args in self.db.execute("""
            select s.id,s.item,s.version,s.recipe,json_extract(s.reading,'$.thread'),t.data,p.answer
            from sessions s join timeline_inputs t on s.id=t.id join parts p on p.id=s.id
            where p.position=0
        """)}

    def test_v1_stamps_and_paid_packet_cursor_survive_a_mixed_queue(self):
        text = "海岸摄影计划改为拍摄灯塔。"
        retry = time.time() + 3600
        paid = dict(self.event, id="prior", refs=[["sid", "2026-02-02 08:00:00", "U1", text]])
        cursor = paths.encode(dict(next=1, repair=True, results=[paid]))
        prior = {
            "empty": ("done", "[]", 0, 0),
            "full": ("done", paths.encode([paid]), 0, 0),
            "pending": ("pending", "[]", 0, 0),
            "partial": ("pending", cursor, 0, 2),
            "invalid": ("invalid", "[]", 0, 5),
            "screened": ("screened", "[]", 0, 0),
            "later": ("pending", "[]", retry, 1),
        }
        self.sync(*(item([msg(i, text) for i in range(1, 14 if key == "partial" else 2)], key=key)
                    for key in (*prior, "fresh")))
        args = self.inputs()
        def stored():
            return {k: row for k, *row in self.db.execute("select * from session_paths")}
        with self.db:
            for key, values in prior.items():
                stamp = paths.digest([V1, *args[key]])
                self.db.execute("insert into session_paths(id,stamp,version,state,events,retry,attempts)"
                                " values(?,?,?,?,?,?,?)", (key, stamp, 1, *values))
        before = stored()
        sent = {}
        def send(key, count, prompt, current):
            sent.setdefault(key, []).append((count, prompt))
            return '{"events":[]}'
        paths.refresh(self.db, "mock", lambda _: True, send)
        self.assertEqual(set(sent), {"pending", "partial", "fresh"})
        for key in sent:
            self.assertEqual(len(sent[key]), 1)
        self.assertEqual(sent["partial"][0][0], 1)
        self.assertEqual(paths.digest(paths.LEGACY_PROMPT), "77791c265444cbead275afbc21ba2501a452e21213562d42f6c01ed8530fb51c")
        self.assertEqual(paths.digest(paths.REPAIR), "948c704d7f026c19d9e14fde93a8206f1e11c19d7622d9ca555584b2cdeeb0e4")
        self.assertTrue(sent["partial"][0][1].startswith(paths.LEGACY_PROMPT + paths.REPAIR))
        self.assertTrue(sent["pending"][0][1].startswith(paths.LEGACY_PROMPT))
        self.assertTrue(sent["fresh"][0][1].startswith(paths.PROMPT))
        self.assertNotEqual(paths.VERSION, V1)
        after = stored()
        self.assertEqual(after["partial"][2:4], ["done", paths.encode([paid])])
        for key in prior:
            old = before[key][0]
            self.assertEqual(after[key][0], old)
            self.assertEqual(paths.compatible_stamp(old, *args[key]), old)
            if key not in ("pending", "partial"):
                self.assertEqual(after[key], before[key])
        fresh = after["fresh"][0]
        self.assertEqual(fresh, paths.compatible_stamp(None, *args["fresh"]))
        self.assertEqual(fresh, paths.compatible_stamp(fresh, *args["fresh"]))
        edited = (*args["empty"][:-1], "different")
        self.assertEqual(paths.compatible_stamp(before["empty"][0], *edited), paths.digest([paths.VERSION, *edited]))
        paths.refresh(self.db, "mock", lambda _: True, lambda *_: self.fail("Repeated completed job"))
        self.assertEqual(stored(), after)

    def test_v1_pending_keeps_its_original_citation_validation_and_retry_policy(self):
        self.sync(item([msg(1, "我准备海岸摄影。", day=1), msg(2, "海岸摄影改为拍摄灯塔。", day=2)]))
        args = self.inputs()["a"]
        prior = paths.digest([V1, *args])
        with self.db:
            self.db.execute("insert into session_paths values('a',?,1,'invalid','[]',3,0)", (prior,))
        def retry(key, count, prompt, current):
            self.assertTrue(prompt.startswith(paths.LEGACY_PROMPT + paths.REPAIR))
            return paths.encode(dict(events=[dict(self.event, refs=["U1", "U2"])]))
        paths.refresh(self.db, "mock", lambda _: True, retry)
        self.assertEqual(self.db.execute("select stamp,state,attempts from session_paths").fetchone(),
                         (prior, "done", 3))
        self.assertEqual(len(paths.report(self.db, None)[0]["refs"]), 2)

    def test_v2_starts_with_a_complete_example_and_preserves_evidence_dates(self):
        self.sync(item([msg(1, "海岸摄影项目我决定改拍灯塔。", day=1),
                        msg(2, "海岸摄影的灯塔组照我已完成。", day=2)]))
        def send(key, count, prompt, current):
            self.assertTrue(prompt.startswith("从单次对话抽取长期项目、个人目标的关键经过。"))
            first = prompt.index('{"events":')
            example = json.JSONDecoder().raw_decode(prompt[first:])[0]["events"]
            self.assertTrue(example)
            self.assertTrue(all(set(row) == set(self.event) for row in example))
            self.assertNotIn('严格返回 JSON {"events":[]}', prompt)
            done = dict(self.event, stage="完成", title="拍完灯塔组照", summary="海岸摄影已完成灯塔组照。")
            return paths.encode(dict(events=[self.event, dict(done, refs=["U2"]),
                                              dict(done, refs=["U1", "U2"])]))
        paths.refresh(self.db, "mock", lambda _: True, send)
        self.assertEqual([(e["stage"], e["refs"][0][1][:10]) for e in paths.report(self.db, None)],
                         [("决定", "2026-02-01"), ("完成", "2026-02-02")])

    def test_v2_completion_requires_more_than_a_start_or_a_question(self):
        event = dict(self.event, stage="完成")
        for quote in ("我已开始海岸摄影。", "海岸摄影已完成了吗？", "如果海岸摄影已完成，就去拍灯塔。"):
            row = ["2026-01-01 08:00:00", "U1", quote]
            self.assertIsNone(paths.validate(event, "fake", {"U1": row}))

    def test_backfill_late_edit_and_delete(self):
        current = item([msg(1, "海岸摄影计划改为拍摄灯塔。")])
        self.sync(current)
        first = self.read()
        self.assertEqual(first[0]["stage"], "决定")
        self.assertEqual(self.read(), first)
        self.assertEqual(self.calls, 1)
        prior = item([msg(1, "今天开始做海岸摄影的计划。", day=1)], key="b")
        self.sync(current, prior)
        self.assertEqual(self.read()[-1], first[0])
        self.assertEqual(self.calls, 2)
        self.assertEqual(paths.report(self.db, set()), [])
        self.sync(item([msg(1, "好的")], version=2))
        self.assertEqual(self.read(), [])
        self.assertEqual(self.calls, 2)
        self.sync()
        self.assertEqual(paths.status(self.db), {})

    def test_bad_reference_and_withdrawal(self):
        self.sync(item([msg(1, "海岸摄影计划改为拍摄灯塔。"), msg(2, "已完成", "assistant")]))
        self.assertFalse(self.read(lambda _: False))
        self.assertEqual(self.calls, 0)
        self.event["refs"] = ["U2"]
        self.assertFalse(self.read())
        self.assertEqual(self.calls, 1)
        self.assertEqual(paths.status(self.db), {"pending": 1})

    def test_no_automation(self):
        self.sync(item([msg(1, "Automation: 每天检查海岸摄影任务。")]))
        self.assertFalse(self.read())
        self.assertEqual(self.calls, 0)

    def test_old_duplicate_citations_publish_the_exact_desktop_row(self):
        self.sync(item([msg(1, "海岸摄影计划改为拍摄灯塔。")]))
        first, = self.read()
        last = dict(first, title="海岸摄影改拍灯塔")
        with self.db:
            self.db.execute("update session_paths set events=?", (json.dumps([first, last]),))
        self.assertEqual(paths.report(self.db, None), [last])
        self.assertEqual(self.calls, 1)

    def assertDesktopRows(self, published):
        # SessionReadings accepts only the last exact SQLite row for a (session, path) pair.
        stored = {(e["refs"][0][0], e["id"]): e
                  for raw, in self.db.execute("select events from session_paths")
                  for e in json.loads(raw)}
        self.assertEqual(len({e["id"] for e in published}), len(published))
        for event in published:
            self.assertEqual(stored[event["refs"][0][0], event["id"]], event)

    def test_one_quote_keeps_distinct_stages_and_projects_across_devices(self):
        text = "海岸摄影改拍灯塔，已拍好第一张照片。山间摄影决定改拍溪流。"
        self.sync(item([msg(1, text)]), item([msg(1, text)], key="b"))
        progress = dict(self.event, stage="进展", title="拍好第一张灯塔照片")
        second = dict(self.event, topic="山间摄影", title="决定改拍溪流")
        duplicate = dict(self.event, title="海岸摄影改拍灯塔")

        def generate(key, *_):
            events = [self.event, progress, second, duplicate]
            return json.dumps(dict(events=events if key == "a" else list(reversed(events))))

        paths.refresh(self.db, "mock", lambda _: True, generate)
        published = paths.report(self.db, None)
        self.assertEqual({(e["topic"], e["stage"]) for e in published},
                         {("海岸摄影", "决定"), ("海岸摄影", "进展"), ("山间摄影", "决定")})
        self.assertEqual(len(published), 3)
        self.assertDesktopRows(published)

        def ids(allowed):
            return {(e["topic"], e["stage"]): e["id"] for e in paths.report(self.db, allowed)}

        self.assertEqual(ids({"a"}), ids({"b"}))
        self.assertEqual(ids(None), ids({"b"}))
        self.assertEqual(paths.report(self.db, set()), [])

    def test_qualified_id_survives_late_replay_and_partial_withdrawal(self):
        text = "海岸摄影决定改拍灯塔，已拍好第一张照片。"
        a, b, c = (item([msg(1, text)], key=key) for key in "abc")
        self.sync(a, b)

        def generate(key, *_):
            return json.dumps(dict(events=[dict(self.event, stage="进展" if key == "b" else "决定")]))

        paths.refresh(self.db, "mock", lambda _: True, generate)
        base = "path-" + paths.digest(["project", [("2026-02-02 08:00:00", text)]])[:24]
        self.assertEqual(paths.prepare_report(self.db, {"a"})[0]["id"], base)
        self.assertEqual(paths.report(self.db, {"b"})[0]["id"], base)
        both = paths.prepare_report(self.db, {"a", "b"})
        self.assertEqual(len(both), 2)
        self.assertDesktopRows(both)
        decision, = paths.report(self.db, {"a"})
        self.sync(a, c)
        paths.refresh(self.db, "mock", lambda _: True, generate)
        self.assertEqual(paths.prepare_report(self.db, {"a", "c"}), [decision])
        replica, = paths.report(self.db, {"c"})
        self.assertEqual(replica["id"], decision["id"])
        self.assertDesktopRows([replica])

    def test_legacy_collisions_repair_without_reprocessing_other_passes(self):
        text = "海岸摄影决定改拍灯塔，已拍好第一张照片，接下来整理底片。"
        self.sync(item([msg(1, text)]), item([msg(1, text)], key="b"),
                  item([msg(1, text, day=3)], key="unrelated"))
        self.assertEqual(len(self.read()), 2)
        rows = dict(self.db.execute("select id,events from session_paths"))
        first, = json.loads(rows["a"])
        replay, = json.loads(rows["b"])
        progress = dict(first, stage="进展", title="已拍好首张照片")
        later = dict(replay, stage="待办", title="接下来整理底片")
        with self.db:
            self.db.executemany("update session_paths set events=? where id=?", [
                (paths.encode([first, progress]), "a"), (paths.encode([replay, later]), "b")])
        worker.project_structure.refresh(
            self.db, "mock", lambda _: True, lambda *_: '{"relations":[],"methods":[]}')
        for table in ("session_paths", "session_structure", "session_assignments"):
            self.assertEqual(self.db.execute(f"select count(*) from {table}").fetchone()[0], 3)
        before = self.db.total_changes
        preview = paths.report(self.db, {"a", "b"})
        self.assertEqual(self.db.total_changes, before)
        (self.folder / "timeline.enabled").touch()
        (self.folder / "l3.enabled").touch()
        with self.db:
            self.db.execute("insert into authority values(1,'ok')")
        inventory = worker.Inventory("ok", {}, set(), {"it" + k: (1, "app", 0, "ext" + k) for k in ("a", "b")})
        with (
            patch.object(worker, "FOLDER", self.folder),
            patch.object(worker, "state", return_value=inventory),
            patch.object(worker.maas, "version", return_value="mock"),
            patch.object(worker.maas, "available", return_value=False),
            patch.object(worker.maas, "Batch") as model,
        ):
            worker.update_changes(self.db)
            model.assert_not_called()
        source = (self.folder / "changes.js").read_text()
        exported = json.loads(source.split("window.personosChanges=")[1].strip().removesuffix(";"))["perspectives"]
        self.assertEqual(exported, preview)
        self.assertEqual({e["stage"] for e in exported}, {"决定", "进展", "待办"})
        self.assertEqual(len(exported), 3)
        self.assertDesktopRows(exported)
        self.assertEqual(paths.report(self.db, {"unrelated"}), json.loads(rows["unrelated"]))
        self.assertEqual(paths.report(self.db, {"a"}), [e for e in exported if e["stage"] != "待办"])
        before = self.db.total_changes
        self.assertEqual(paths.plan(self.db, "mock"), [])
        self.assertEqual(worker.project_structure.plan(self.db, "mock"), [])
        self.assertEqual(worker.project_structure.plan(self.db, "mock", assignments=True), [])
        self.assertEqual(paths.prepare_report(self.db, {"a", "b"}), exported)
        self.assertEqual(self.db.total_changes, before)

    def test_reused_l2_gets_history_without_replaying_the_decision_pass(self):
        self.sync(item([msg(1, "海岸摄影计划改为拍摄灯塔。")]))
        with self.db:
            self.db.execute("update parts set answer=json_set(answer,'$.reused',1)")
        worker.changes.refresh(self.db, worker.lookup, "mock", lambda _: True, None)
        self.assertEqual(worker.changes.status(self.db), {"history": 1})
        self.assertEqual(len(self.read()), 1)
        self.assertEqual(len(self.read()), 1)
        self.assertEqual(self.calls, 1)
        self.assertEqual(worker.changes.status(self.db), {"history": 1})

    def test_invalid_history_retried_in_short_windows_and_reused(self):
        self.sync(item([msg(i, f"在不同天气下拍摄海岸区域的灯塔{i}") for i in range(1, 42)]))
        paths.plan(self.db, "mock")
        with self.db:
            self.db.execute("update session_paths set state='invalid', attempts=3")

        def repair(key, count, prompt, current):
            self.assertTrue(current())
            self.assertLessEqual(count, 24)
            self.calls += 1
            return '{"events":[]}'

        paths.refresh(self.db, "mock", lambda _: True, repair)
        self.assertEqual(paths.status(self.db), {"done": 1})
        self.assertGreater(self.calls, 1)
        calls = self.calls
        self.assertEqual(self.read(), [])
        self.assertEqual(self.calls, calls)

    def test_bounded_failures_and_revoke_during_generation(self):
        self.sync(item([msg(1, "海岸摄影计划改为拍摄灯塔。")]))
        live = True

        def withdraw(*args):
            nonlocal live
            live = False
            return json.dumps({"events": [self.event]})

        paths.refresh(self.db, "mock", lambda _: live, withdraw)
        self.assertEqual(paths.report(self.db, None), [])
        self.assertEqual(paths.status(self.db), {"pending": 1})
        self.event.update(refs=["U1000"])
        for _ in range(8):
            self.assertEqual(self.read(), [])
            with self.db:
                self.db.execute("update session_paths set retry=0")
        self.assertEqual(self.calls, 5)
        self.assertEqual(paths.status(self.db), {"invalid": 1})

    def test_refuse_unearned_completion_and_ambiguous_evidence(self):
        event = dict(self.event, stage="完成")
        row = ["2026-01-02 12:00:00", "U1", "请把海岸摄影计划完成。"]
        self.assertIsNone(paths.validate(event, "fake", {"U1": row}))
        self.assertEqual(paths.packets([row, row], "", ""), [])
        self.assertEqual(paths.packets([[row[0], "A1", row[2]]], "", ""), [])

    def test_navigation_uses_literal_text_instead_of_generated_ellipsis(self):
        prefix = "海" * 65
        for source, expected in ((prefix + "风很大", prefix), ("海风很大，决定回去…", "海风很大，决定回去…")):
            row = ["2026-01-02 12:00:00", "U1", worker.timeline.excerpt(source, 66)]
            event = paths.validate(self.event, "fake", {"U1": row})
            self.assertEqual(event["refs"][0][-1], expected)
            self.assertIn(event["refs"][0][-1], source)
