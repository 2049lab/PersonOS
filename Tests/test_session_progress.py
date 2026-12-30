"""Synthetic progress, pause and restart checks. No user library or network."""

from __future__ import annotations

import hashlib
import json
import os
import sqlite3
import tempfile
import unittest
from contextlib import closing
from pathlib import Path
from unittest.mock import patch
from uuid import uuid4

import httpx

from test_session_memory import Model, item, msg, worker
import maas
import managed
import session_readings

FIELDS = {"version", "pid", "stage", "state", "completed", "total", "pending", "l1_sessions", "l2_sessions",
          "retry", "blocked", "in_flight", "started_at", "updated_at", "elapsed"}


class CheckpointChecks(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.path = Path(temp.name) / "Synthetic library.db"
        with closing(sqlite3.connect(self.path)) as db:
            db.executescript("""
                pragma journal_mode=wal;
                create table policy(key primary key, value);
                insert into policy values('agents', 'on');
                pragma wal_checkpoint(truncate);
            """)
        self.journal = Path(str(self.path) + "-wal")
        self.assertFalse(self.journal.exists())

    def test_checkpointed_library_reopens_read_only_and_sees_live_withdrawal(self):
        # Apple's SQLite can fail only at first schema access. Emulate this on
        # the bundled Python SQLite too, which otherwise creates its own WAL.
        real = sqlite3.connect
        class ColdReader(sqlite3.Connection):
            def execute(self, statement, *args):
                if "query_only" not in statement.lower():
                    raise sqlite3.OperationalError("unable to open database file")
                return super().execute(statement, *args)

        def connect(url, **kwargs):
            if "mode=ro" in url and not self.journal.exists():
                kwargs["factory"] = ColdReader
            return real(url, **kwargs)

        before = self.path.read_bytes()
        with patch.object(sqlite3, "connect", side_effect=connect):
            with closing(session_readings.readonly(self.path)) as reader:
                self.assertEqual(reader.execute("pragma query_only").fetchone(), (1,))
                self.assertEqual(session_readings._registry(reader)[0], set())
                self.assertEqual(self.path.read_bytes(), before)
                with closing(real(self.path)) as writer, writer:
                    writer.execute("update policy set value='off'")
                self.assertEqual(session_readings._registry(reader)[0], {"agents"})
                reader.execute("pragma query_only=off")
                with self.assertRaises(sqlite3.OperationalError):
                    reader.execute("delete from policy")

    def test_live_wal_or_busy_database_never_triggers_recovery(self):
        for error in ("database is locked", "unable to open database file"):
            if error.startswith("unable"):
                self.journal.touch()
            with patch.object(sqlite3, "connect", side_effect=sqlite3.OperationalError(error)) as connect:
                with self.assertRaises(sqlite3.OperationalError):
                    session_readings.readonly(self.path)
                self.assertEqual(connect.call_count, 1)
                self.assertIn("mode=ro", connect.call_args.args[0])


class ProgressChecks(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)
        self.folder = self.home / "TiMem/sessions"
        self.folder.mkdir(mode=0o700, parents=True)
        self.path = self.folder / "progress.json"
        self.lib = self.home / "PersonOS.sqlite3"
        self.db = self.enterContext(closing(sqlite3.connect(self.lib)))
        self.db.executescript("""
            pragma journal_mode=WAL;
            create table policy(key text primary key, value text);
            create table audit(stamp,channel,action,item);
        """)
        self.inventory = worker.Inventory("ok", {}, set(), {})
        self.objects = {}
        for field, value in dict(SUPPORT=self.home, FOLDER=self.folder, ARCHIVE=self.home / "archive").items():
            self.enterContext(patch.object(worker, field, value))
        self.enterContext(patch.object(worker, "state", side_effect=lambda *_: self.inventory))
        self.enterContext(patch.object(worker, "snapshot", side_effect=lambda a, d, ids: [self.objects[i] for i in ids]))
        self.enterContext(patch.object(maas, "version", return_value="synthetic"))
        self.enterContext(patch.object(maas, "private", return_value={"model": "synthetic"}))
        self.enterContext(patch.object(maas, "credentials", return_value=(
            "https://example.test/v1/chat/completions", "fake-credential")))
        self.post = self.enterContext(patch.object(httpx.Client, "post", side_effect=self.reply))
        self.add("fixture-identifier")

    def add(self, key):
        row = item([msg(1, "我决定用蓝色方案。")], key=key)
        self.inventory.versions[row["item_id"]] = (1, "app", 0, row["external_id"])
        self.objects[row["external_id"]] = row

    def pause(self, switch=True):
        with closing(sqlite3.connect(self.lib)) as db, db:
            db.execute("insert or replace into policy values('session_memory_paused',?)",
                       ("on" if switch else "off",))

    def read(self):
        self.assertEqual(self.path.stat().st_mode & 0o777, 0o600)
        doc = json.loads(self.path.read_text())
        self.assertEqual(set(doc), FIELDS)
        self.assertEqual(doc["version"], 1)
        self.assertLessEqual(doc["completed"], doc["total"])
        self.assertGreaterEqual(doc["elapsed"], 0)
        for secret in ("蓝色方案", "fixture-identifier", "fake-credential", "synthetic", "example.test"):
            self.assertNotIn(secret, json.dumps(doc, ensure_ascii=False))
        return doc

    def reply(self, *_args, **_kwargs):
        return httpx.Response(200, json=dict(model="synthetic", choices=[
            dict(message=dict(content=Model().generate("")), finish_reason="stop")]))

    def test_pause_is_not_a_change_of_grant_but_never_allows_new_audits(self):
        generation = managed.registry(self.db)
        self.pause()
        self.assertEqual(managed.registry(self.db), generation)
        self.assertFalse(maas.authorize(self.home, "synthetic", 1, "fixture"))
        self.assertEqual(self.db.execute("select count(*) from audit").fetchone()[0], 0)

    def test_running_snapshot_does_not_require_the_main_database(self):
        def during_request(*args, **kwargs):
            with patch.object(worker, "state", side_effect=AssertionError("expensive poll")):
                current = worker.main("progress")
                self.assertEqual(current, self.read())
                self.assertEqual(current["stage"], "l2")
                self.assertEqual(current["state"], "running")
                self.assertEqual(current["in_flight"], 1)
            return self.reply()
        self.post.side_effect = during_request
        worker.main("run")
        self.assertEqual(self.read()["state"], "completed")
        self.assertEqual(self.read()["in_flight"], 0)
        self.assertEqual(self.read()["l2_sessions"], 1)

    def test_pause_during_a_paid_call_commits_it_once_and_resume_runs_only_the_rest(self):
        self.add("another")
        def during_request(*args, **kwargs):
            self.pause()
            return self.reply()
        self.post.side_effect = during_request
        with patch.object(worker, "CONCURRENCY", 1):
            result = worker.main("run")
        self.assertEqual(result["l2_sessions"], 1)
        self.assertEqual(self.post.call_count, 1)
        current = self.read()
        self.assertEqual((current["state"], current["stage"]), ("paused", "l2"))
        self.assertEqual((current["completed"], current["total"], current["pending"]), (1, 2, 1))
        self.assertEqual((current["l1_sessions"], current["l2_sessions"]), (2, 1))
        self.assertTrue(worker.main("run")["paused"])
        self.assertEqual(self.read()["completed"], 1)
        self.assertEqual(self.post.call_count, 1)
        self.pause(False)
        self.post.side_effect = self.reply
        self.assertEqual(worker.main("run")["l2_sessions"], 2)
        self.assertEqual(worker.main("run")["l2_sessions"], 2)
        self.assertEqual(self.post.call_count, 2)
        self.assertEqual(len(set(self.db.execute("select item from audit"))), 2)

    def test_transient_progress_write_failure_cannot_discard_an_in_flight_answer(self):
        replace = os.replace
        fail = False
        def reply(*args, **kwargs):
            nonlocal fail
            fail = True
            worker.progress.active.last = 0
            return self.reply()
        def once(src, dst):
            nonlocal fail
            if fail and dst == self.path:
                fail = False
                raise OSError("temporary")
            return replace(src, dst)
        self.post.side_effect = reply
        with patch.object(os, "replace", side_effect=once):
            self.assertEqual(worker.main("run")["l2_sessions"], 1)
            self.assertFalse(fail)
        self.assertEqual(worker.main("run")["l2_sessions"], 1)
        self.assertEqual(self.post.call_count, 1)
        self.assertEqual(list(self.folder.glob(".progress-*")), [])

    def test_withdrawal_takes_precedence_over_pause(self):
        worker.main("run")
        self.pause()
        self.inventory = worker.Inventory("paused", {}, {"agents"}, {})
        self.assertEqual(worker.main("index")["state"], "paused")
        with closing(worker.open_db(self.folder)) as db:
            self.assertEqual(worker.stats(db)["sessions"], 0)

    def test_managed_pause_does_not_override_parent_pipe_revocation(self):
        worker.ARCHIVE.mkdir()
        (worker.ARCHIVE / "kristal.db").touch()
        endpoint = "https://example.test/v1/chat/completions"
        generation = str(uuid4())
        route = "synthetic/" + hashlib.sha256(endpoint.encode()).hexdigest()
        settings = dict(generation=generation, model_id="provider/synthetic", route=route, l2="on",
                        history="on", l3="off", since="1")
        with self.db:
            self.db.executemany("insert into policy values(?,?)",
                                [("session_memory_" + k, v) for k, v in settings.items()])
        request = dict(action="run", support=str(self.home), archive=str(worker.ARCHIVE),
                       generation=generation, endpoint=endpoint, apiKey="fake-credential",
                       model="synthetic", modelID="provider/synthetic", history=True, l3=False)
        attached = True
        def close_during_send(*args, **kwargs):
            nonlocal attached
            self.pause()
            attached = False
            return self.reply()
        self.post.side_effect = close_during_send
        with patch.dict(os.environ):
            result = managed.execute(request, connected=lambda: attached)
        self.assertEqual(result["issue"], "revoked")
        with closing(worker.open_db(self.folder)) as db:
            self.assertEqual(worker.stats(db)["l2_sessions"], 0)
        self.assertEqual(self.read()["state"], "interrupted")

    def test_idle_retry_is_waiting_and_does_not_repeat_the_model_or_count_finished(self):
        self.post.side_effect = httpx.ReadTimeout("fictional")
        for _ in range(2):
            worker.main("run")
            report = self.read()
            self.assertEqual(report["state"], "waiting")
            self.assertEqual((report["pending"], report["retry"]), (1, 1))
        self.assertEqual(self.post.call_count, 1)

    def test_interrupted_marker_cannot_replay_arbitrary_file_contents(self):
        worker.main("run")
        safe = self.read()
        self.path.write_text(json.dumps({**safe, "secret": "fake-credential"}))
        self.assertEqual(worker.main("progress"), {"state": "waiting"})
        self.path.write_text(json.dumps({**safe, "state": "running", "pid": 5000000, "in_flight": 1}))
        status = worker.main("progress")
        self.assertEqual((status["state"], status["in_flight"]), ("interrupted", 0))
        self.path.chmod(0o644)
        self.assertEqual(worker.main("progress"), {"state": "waiting"})

    def test_one_item_check_matches_full_scope_for_grants_devices_and_tombstones(self):
        self.db.executescript("""
            create table studio_origins(item text,device text,primary key(item, device));
            insert into studio_origins values('a','first'),('b','second');
        """)
        worker.ARCHIVE.mkdir()
        source = self.enterContext(closing(sqlite3.connect(worker.ARCHIVE / "kristal.db")))
        source.executescript("""
            create table kristal_permissions(user_id,permission_id,level,scope,item_ids,updated_at);
            create table kristal_items(item_id text primary key,account_domain,user_id,owner_app_id,
                                       subtype,version,visibility,updated_at,external_id,deleted_ms);
            insert into kristal_items values
                ('ita','default','local','personos','agent.session',1,'app',0,'exta',null),
                ('itb','default','local','personos','agent.session',1,'app',0,'extb',null);
        """)
        def read(*args):
            return session_readings.state(self.home, worker.ARCHIVE, *args)
        initial = read()
        target = ("a", "ita")
        self.assertEqual(set(initial.versions), {"ita", "itb"})
        self.assertEqual(set(read(target).versions), {"ita"})
        self.assertEqual(read(target).devices, {"a": ["first"]})
        for connection, statement, expected in (
            (source, "update kristal_items set version=2 where item_id='itb'", True),
            (self.db, "insert into studio_origins values('a','new')", False),
            (self.db, "delete from studio_origins where device='new'", True),
            (source, "insert into kristal_permissions values('local','p',1,'x','[]',0)", False),
            (source, "delete from kristal_permissions", True),
            (self.db, "insert into policy values('restore:a','off')", False),
            (self.db, "delete from policy", True),
            (source, "update kristal_items set deleted_ms=91 where item_id='ita'", False),
            (self.db, "insert into policy values('agents','off')", False),
        ):
            with connection:
                connection.execute(statement)
            for snapshot in (read(), read(target)):
                self.assertEqual(worker.unchanged(initial, snapshot, *target), expected)

    def test_failed_pass_only_reports_the_stage(self):
        with patch.object(worker, "tick", side_effect=ValueError("fixture-identifier")):
            with self.assertRaises(ValueError):
                worker.main("index")
        self.assertEqual(self.read()["state"], "failed")

    def test_legacy_has_text_is_optional_and_completed_l3_phases_stay_byte_identical(self):
        for name in ("timeline.enabled", "l3.enabled"):
            (self.folder / name).touch(mode=0o600)
        next(iter(self.objects.values()))["payload"]["messages"] = [
            msg(1, "我决定采用蓝色方案，别名蓝天计划。")
        ]
        def send(*args, **kwargs):
            prompt = kwargs["json"]["messages"][1]["content"]
            if "summary_refs" in prompt:
                return self.reply()
            if "aliases" in prompt:
                result = dict(links=[], aliases=[])
            elif "relations" in prompt:
                result = dict(relations=[], methods=[])
            else:
                event = dict(topic="蓝色方案", kind="决定", title="确定蓝色方案",
                             summary="决定采用蓝色方案，别名蓝天计划。", refs=["U1"])
                if "project" in prompt:
                    event.update(kind="project", stage="决定", background="", next="")
                result = dict(events=[event])
            return httpx.Response(200, json=dict(model="synthetic", choices=[
                dict(message=dict(content=json.dumps(result)), finish_reason="stop")]))
        self.post.side_effect = send
        worker.main("run")
        self.assertEqual(self.post.call_count, 5)
        self.post.reset_mock()
        with closing(worker.open_db(self.folder)) as db:
            tables = ("parts", "session_changes", "session_paths", "session_structure", "session_assignments")
            def snapshot():
                return {t: db.execute(f"select * from {t}").fetchall() for t in tables}
            with db:
                db.execute("update sessions set reading=json_remove(reading,'$.has_text')")
            original = snapshot()
            for _ in range(2):
                result = worker.main("run")
                self.assertEqual(result["l2_sessions"], 1)
                self.assertEqual(self.read()["l2_sessions"], 1)
                self.assertEqual(snapshot(), original)
            with db:
                for table in tables[1:]:
                    db.execute(f"update {table} set version=version-1")
            before_pause = snapshot()
            self.pause()
            for action in ("index", "run", "l3"):
                self.assertTrue(worker.main(action)["paused"])
                self.assertEqual(snapshot(), before_pause)
            self.post.assert_not_called()

    def test_split_l3_stops_between_packets_and_does_not_repeat_the_paid_prefix(self):
        with closing(worker.open_db(self.folder)) as db:
            rows = [msg(n, "我决定用蓝色方案。") for n in range(4)]
            jobs = worker.reconcile(db, [item(rows)], {}, "test", "synthetic", lambda: True, for_timeline=True)
            for job in jobs:
                worker.finish(db, job, Model(), lambda: True)
            calls = []
            def generate(key, count, prompt, current):
                calls.append(prompt)
                if len(calls) == 1:
                    self.pause()
                return '{"events":[]}'
            with patch.object(worker.project_paths, "WINDOW", 2):
                for expected in (1, 2, 2):
                    with worker.progress.track(self.folder, lambda: maas.paused(self.home)):
                        worker.project_paths.refresh(db, "synthetic", lambda _: True, generate)
                    self.assertEqual(len(calls), expected)
                    self.pause(False)
            self.assertNotEqual(calls[0], calls[1])
            self.assertEqual(worker.project_paths.status(db), {"done": 1})
