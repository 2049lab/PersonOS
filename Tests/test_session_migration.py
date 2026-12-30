"""Offline standalone to managed handoff, using only synthetic conversations."""

import fcntl
import hashlib
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import time
import unittest
from contextlib import closing
from pathlib import Path
from unittest.mock import patch

from test_session_memory import Model, item, msg, worker

SCRIPT = Path(__file__).resolve().parents[1] / "Scripts/session_memory/migration.py"
ENDPOINT = hashlib.sha256(b"https://fixture.invalid/chat/completions").hexdigest()
ROUTE = "fixture/" + ENDPOINT
TARGET = dict(modelID="fixture-provider/fixture", route=ROUTE, history=True, l3=True)


class Migration(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.source = self.root / "old support"
        self.sandbox = self.root / "rehearsal"
        base = self.source / "Runtime/session-memory"
        release = base / "release.fixture"
        self.route = release / "Scripts/session_memory/route.json"
        self.route.parent.mkdir(mode=0o700, parents=True)
        self.route.write_text(json.dumps(dict(model="fixture", endpoint=ENDPOINT)))
        self.route.chmod(0o600)
        (base / "current").symlink_to(release.name)
        self.queue = self.source / "TiMem/sessions"
        self.db = worker.open_db(self.queue)
        self.addCleanup(self.db.close)
        self.path = self.queue / "reading.sqlite3"
        self.path.chmod(0o600)
        for flag in ("worker.lock", "timeline.enabled", "l3.enabled"):
            (self.queue / flag).touch(mode=0o600)
        self.registry = self.source / "PersonOS.sqlite3"
        with closing(sqlite3.connect(self.registry)) as db, db:
            db.executescript("""
                create table policy(key text primary key,value text);
                insert into policy values('unrelated','private-configuration');
                create table unrelated(secret text);
                insert into unrelated values('private-configuration');
            """)
        self.registry.chmod(0o600)
        body = "我决定以后把灯塔计划改称海岸摄影计划，坚持按月拍摄。"
        jobs = worker.reconcile(
            self.db, [item([msg(1, body)], key=k) for k in ("complete", "later", "blocked", "waiting")],
            {}, "stamp", ROUTE, lambda: True, for_timeline=True)
        worker.finish(self.db, next(j for j in jobs if j.key == "complete"), Model(), lambda: True)
        with self.db:
            self.db.execute("update parts set attempts=2,retry=? where id='later'", (time.time()+3600,))
            self.db.execute("update parts set attempts=4,retry=null where id='blocked'")
        worker.changes.refresh(self.db, worker.lookup, ROUTE, lambda _: True, lambda *_: '{"events":[]}')
        worker.project_paths.refresh(self.db, ROUTE, lambda _: True, lambda *_: '{"events":[]}')
        worker.project_structure.refresh(self.db, ROUTE, lambda _: True,
                                         lambda *_: '{"relations":[],"methods":[],"aliases":[],"links":[]}')
        self.db.execute("pragma journal_mode=delete")
        self.env = dict(HOME=str(self.root), CFFIXED_USER_HOME=str(self.root), PATH="/usr/bin:/bin",
                        LANG="en_US.UTF-8")

    def cli(self, *args, target=None, ok=True):
        command = [sys.executable, "-IB", SCRIPT, *args]
        if "rollback" not in args:
            command.extend(["--support", self.source])
        if target is not None:
            command.append("--target-stdin")
        result = subprocess.run(command, cwd=self.root, env=self.env, text=True, capture_output=True,
                                input=json.dumps(target)+"\n" if target is not None else None, timeout=20)
        self.assertEqual(result.stderr, "")
        self.assertEqual(result.returncode, 0 if ok else 2, result.stdout)
        for forbidden in (str(self.root), ROUTE, "灯塔计划", "蓝色", "private-configuration", "fixture-provider"):
            self.assertNotIn(forbidden, result.stdout)
        return json.loads(result.stdout)

    def simulate(self, *args, **kwargs):
        return self.cli("simulate", "--sandbox", self.sandbox, "--confirm-simulation", *args, target=TARGET, **kwargs)

    def test_default_is_read_only_with_empty_wal_and_counts_all_queues(self):
        self.db.execute("pragma journal_mode=wal")
        self.db.execute("pragma wal_checkpoint(truncate)")
        before = sorted(self.source.rglob("*"))
        report = self.cli()
        self.assertEqual(report["state"], "compatible")
        self.assertFalse(report["checks"]["target"])
        self.assertEqual(before, sorted(self.source.rglob("*")))
        summary = report["counts"]["l2"]
        self.assertEqual([summary[k] for k in ("sessions", "complete", "pending", "blocked", "backoff", "due")],
                         [4, 1, 3, 1, 1, 1])
        self.assertEqual(summary["retry"], 1)
        for stage in ("changes", "paths", "structure", "assignments"):
            self.assertEqual(report["counts"][stage]["matched"], 1)
            self.assertEqual(report["counts"][stage]["matched_done"], report["counts"][stage]["done"])
        unchecked = self.cli("preflight", target=TARGET)
        self.assertFalse(unchecked["checks"]["deliverable"])
        self.assertFalse(unchecked["checks"]["archive"])
        self.assertFalse(self.sandbox.exists())
        self.assertEqual(self.simulate()["fingerprints"], report["fingerprints"])

    def test_active_wal_neither_drops_uncheckpointed_work_nor_updates_shared_memory(self):
        self.db.execute("pragma journal_mode=wal")
        with self.db:
            self.db.execute("update parts set attempts=3 where id='later'")
        shm = Path(str(self.path) + "-shm")
        before = shm.read_bytes()
        self.assertIn("active_wal", self.cli(ok=False)["issues"])
        self.assertEqual(shm.read_bytes(), before)

    def make_archive(self):
        # Only immutable item metadata and grant data exist. A payload query fails.
        self.archive = self.root / "detached"
        self.archive.mkdir(mode=0o700)
        path = self.archive / "kristal.db"
        path.touch(mode=0o600)
        self.source_db = sqlite3.connect(path)
        self.addCleanup(self.source_db.close)
        with self.source_db as db:
            db.executescript("""
                create table kristal_items(item_id text primary key,version integer,visibility text,
                    updated_at text,external_id text,owner_app_id text default 'personos',
                    account_domain text default 'default',user_id text default 'local',
                    subtype text default 'agent.session',kind text default 'conversation',deleted_ms integer);
                create table kristal_permissions(permission_id text,level text,scope text,item_ids text,
                    updated_at text,user_id text);
            """)
            db.executemany("""insert into kristal_items(item_id,version,visibility,updated_at,external_id)
                              values(?,?,'app','time',?)""",
                           [(item_id, version, "po-"+worker.story_sources.digest(key))
                            for key, item_id, version in self.db.execute("select id,item,version from sessions")])
        inventory = worker.state(self.source, self.archive)
        with self.db:
            self.db.execute("insert into authority values(1,?)", (inventory.access,))
            self.db.execute("update state set stamp=?", (worker.digest([inventory.stamp, ROUTE]),))

    def test_archive_only_reads_metadata_and_is_not_copied_or_required_on_rollback(self):
        self.make_archive()
        report = self.cli("--archive", self.archive, target=TARGET)
        self.assertEqual(report["state"], "ready")
        self.assertTrue(report["checks"]["deliverable"])
        self.assertEqual(report["counts"]["archive"]["matched"], 4)
        with self.source_db as db:
            db.execute("update kristal_items set version=2 where item_id='itcomplete'")
            db.execute("update kristal_items set deleted_ms=10 where item_id='itwaiting'")
            db.execute("delete from kristal_items where item_id='itlater'")
            db.execute("update kristal_items set visibility='hidden' where item_id='itblocked'")
        report = self.simulate("--archive", self.archive)
        self.assertEqual(report["state"], "paused")
        self.assertFalse(report["checks"]["deliverable"])
        self.assertEqual(report["counts"]["quarantined_sessions"], 4)
        archive = report["counts"]["archive"]
        self.assertEqual((archive["newer"], archive["deleted"], archive["revoked"]), (1, 2, 1))
        self.assertFalse(list(self.sandbox.rglob("kristal.db")))
        self.assertEqual(self.cli("rollback", "--sandbox", self.sandbox)["state"], "rolled_back")

    def test_archive_uses_original_grants_device_membership_and_domain_visibility(self):
        self.make_archive()
        with self.source_db as db:
            db.execute("update kristal_items set visibility='domain' where item_id='itwaiting'")
        with closing(sqlite3.connect(self.registry)) as db, db:
            db.executescript("""create table studio_origins(item text,device text);
                                 insert into studio_origins values ('complete','other');""")
        report = self.cli("--archive", self.archive, target=TARGET)
        self.assertEqual(report["counts"]["archive"]["devices"], 1)
        self.assertEqual(report["counts"]["archive"]["revoked"], 1)
        self.assertEqual(report["counts"]["quarantined_sessions"], 2)
        with closing(sqlite3.connect(self.registry)) as db, db:
            db.execute("insert into policy values('restore:later','off')")
        report = self.cli("--archive", self.archive, target=TARGET)
        self.assertFalse(report["checks"]["authority"])
        self.assertGreaterEqual(report["counts"]["archive"]["revoked"], 2)
        self.assertFalse(report["checks"]["deliverable"])

    def test_archive_forbids_payload_and_stops_if_the_snapshot_changes_during_backup(self):
        import migration
        self.make_archive()
        with self.source_db as db:
            db.execute("alter table kristal_items add column payload text")
        with migration.readonly(self.archive / "kristal.db") as db:
            db.set_authorizer(migration.metadata_only)
            with self.assertRaises(sqlite3.DatabaseError):
                db.execute("select payload from kristal_items")
        with self.assertRaisesRegex(migration.Refused, "changed"):
            with migration.source_snapshot(self.source, TARGET, self.archive):
                with self.source_db as db:
                    db.execute("update kristal_items set version=2")

    def test_route_model_scope_and_explicit_consent(self):
        for override in (dict(history=False), dict(l3=False), dict(modelID="provider/other"),
                         dict(route="fixture/" + "b"*64), dict(apiKey="private-configuration")):
            with self.subTest(override=override):
                self.assertEqual(self.cli(target=TARGET | override, ok=False)["state"], "refused")
        self.cli("simulate", "--sandbox", self.sandbox, target=TARGET, ok=False)
        self.cli("simulate", "--sandbox", self.sandbox, "--confirm-simulation", ok=False)
        self.assertFalse(self.sandbox.exists())
        self.route.unlink()
        self.assertIn("route", self.simulate(ok=False)["issues"])
        self.assertFalse(self.sandbox.exists())

    def test_detects_recipe_and_fingerprint_collisions(self):
        with self.db:
            self.db.execute("update sessions set recipe='different' where id='blocked'")
            self.db.execute("update parts set fingerprint=(select fingerprint from parts where id='later') where id='waiting'")
        report = self.cli(ok=False)
        self.assertIn("l2_recipe", report["issues"])
        self.assertIn("fingerprint_collision", report["issues"])

    def test_completed_l3_with_same_totals_but_changed_extractor_is_not_reusable(self):
        for table in ("changes", "paths", "structure", "assignments"):
            with self.subTest(table=table):
                old = self.db.execute(f"select stamp from session_{table}").fetchone()[0]
                with self.db:
                    self.db.execute(f"update session_{table} set stamp='different'")
                report = self.cli(ok=False)
                self.assertIn(table+"_stamp", report["issues"])
                self.assertEqual(report["counts"][table]["mismatch"], 1)
                with self.db:
                    self.db.execute(f"update session_{table} set stamp=?", (old,))

    def test_original_empty_and_nonempty_readings_without_has_text_remain_verifiable(self):
        with self.db:
            self.db.execute("update sessions set reading=json_remove(reading,'$.has_text')")
            blank = worker.encode(dict(model="fixture", revision=worker.digest([]), summary_refs=[]))
            self.db.execute("""insert into sessions select 'empty','empty-original',1,recipe,
                               source,devices,at,? from sessions where id='complete'""", (blank,))
        report = self.cli(target=TARGET)
        self.assertEqual(report["counts"]["l2"]["empty"], 1)
        self.assertEqual(report["counts"]["l2"]["legacy"], 5)
        with self.db:
            self.db.execute("delete from parts where id='waiting'")
        self.assertIn("l2_parts", self.cli(ok=False)["issues"])

    def test_stale_versions_are_quarantined_without_replay_or_hiding_an_extractor_change(self):
        with self.db:
            self.db.execute("update sessions set version=2 where id='complete'")
        report = self.cli(target=TARGET)
        self.assertEqual(report["state"], "quarantined")
        self.assertFalse(report["checks"]["deliverable"])
        self.assertEqual(report["counts"]["quarantined_sessions"], 1)
        for stage in ("changes", "paths", "structure", "assignments"):
            counts = report["counts"][stage]
            self.assertEqual((counts["stale"], counts["mismatch"], counts["matched"]), (1, 0, 0))
            self.assertEqual(counts["matched_done"], 0)
        paused = self.simulate()
        self.assertEqual(paused["state"], "paused")
        self.assertFalse(paused["checks"]["deliverable"])
        self.assertEqual(paused["fingerprints"], report["fingerprints"])
        with self.db:
            self.db.execute("update session_changes set version=3")
        self.assertIn("changes_stamp", self.cli(ok=False)["issues"])

    def test_refuses_missing_merge_dependencies_bad_history_or_foreign_keys(self):
        with self.db:
            self.db.execute("insert into dependencies select id,fingerprint,'unknown' from parts where id='waiting'")
            self.db.execute("""update parts set answer=json_set(answer,'$.reused',1,'$.model','other')
                             where id='complete'""")
        report = self.cli(ok=False)
        self.assertIn("merge_plan", report["issues"])
        self.assertIn("history", report["issues"])
        self.db.execute("pragma foreign_keys=off")
        with self.db:
            self.db.execute("insert into validation values('orphan','unknown','bad')")
        self.assertIn("foreign_keys", self.cli(ok=False)["issues"])

    def adopt(self, *, empty=False, bad_pointer=False):
        row = self.db.execute("""select s.item,s.recipe,p.answer,s.reading from sessions s join parts p using(id)
                                 where s.id='complete'""").fetchone()
        item_id, recipe, answer, reading = row
        original = json.loads(reading)
        thread = original["thread"]
        revision = worker.digest(["historical", "fixture"])
        old = dict(json.loads(answer), model="fixture", revision=revision, reused=True,
                   id=thread[:16], agent="Codex", stream="AI")
        for cite in old["citations"].values():
            cite["ptr"] = worker.story_sources.digest(thread + "|" + cite["id"])
            if bad_pointer:
                cite["ptr"] = "wrong"
        with self.db:
            if empty:
                original.pop("has_text", None)
                original.update(summary_refs=[], revision=worker.digest([]))
                self.db.execute("update sessions set reading=? where id='complete'", (worker.encode(original),))
            self.db.execute("update parts set answer=?,fingerprint=? where id='complete'",
                            (worker.encode(old), worker.digest([recipe, item_id, revision])))
        worker.changes.plan(self.db, worker.lookup, ROUTE)
        worker.project_paths.plan(self.db, ROUTE)

    def test_valid_adopted_history_is_bound_to_the_existing_original_and_model(self):
        self.adopt()
        report = self.cli(target=TARGET)
        self.assertEqual(report["counts"]["l2"]["reused"], 1)
        with self.db:
            self.db.execute("update sessions set item='another' where id='complete'")
        self.assertIn("history", self.cli(ok=False)["issues"])

    def test_adoption_with_no_clean_text_keeps_separate_historical_evidence(self):
        self.adopt(empty=True)
        report = self.cli(target=TARGET)
        self.assertEqual(report["counts"]["l2"]["reused_empty"], 1)
        self.assertEqual(report["counts"]["l2"]["unverified"], 0)
        self.assertEqual(report["counts"]["l2"]["inconsistent"], 0)
        self.adopt(empty=True, bad_pointer=True)
        report = self.cli(target=TARGET)
        self.assertEqual(report["state"], "quarantined")
        self.assertEqual(report["counts"]["l2"]["unverified"], 1)
        self.assertEqual(report["counts"]["quarantined_sessions"], 1)
        self.assertFalse(report["checks"]["deliverable"])

    def test_closed_database_preflight_does_not_change_a_single_source_file(self):
        self.db.close()

        def contents():
            return {p: (p.stat().st_mtime_ns, hashlib.sha256(p.read_bytes()).digest())
                    for p in self.source.rglob("*") if p.is_file()}

        before = contents()
        self.cli()
        self.assertEqual(contents(), before)

    def test_invalid_cli_never_echoes_an_unexpected_argument(self):
        self.cli("--api-key", "private-configuration", ok=False)

    def test_locked_writer_and_managed_source_are_not_adopted(self):
        with (self.queue / "worker.lock").open("rb") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            self.assertIn("busy", self.simulate(ok=False)["issues"])
        with closing(sqlite3.connect(self.registry)) as db, db:
            db.execute("insert into policy values('session_memory_generation','existing')")
        self.assertIn("managed", self.simulate(ok=False)["issues"])
        self.assertFalse(self.sandbox.exists())

    def test_paused_rehearsal_has_zero_replay_and_can_roll_back(self):
        source = self.cli()
        result = self.simulate()
        self.assertEqual(result["state"], "paused")
        self.assertEqual(result["fingerprints"], source["fingerprints"])
        current = self.sandbox / "current"
        self.assertEqual(current.resolve(), self.sandbox / "managed")
        with closing(sqlite3.connect(current / "PersonOS.sqlite3")) as db:
            policy = dict(db.execute("select * from policy"))
            self.assertEqual(policy["session_memory_paused"], "on")
            self.assertEqual(policy["chat"], "off")
            self.assertEqual(policy["session_memory_route"], ROUTE)
            self.assertNotIn("unrelated", policy)
            self.assertEqual(db.execute("select count(*) from audit").fetchone()[0], 0)
        self.assertFalse((current / "Runtime/session-memory/current").exists())
        with closing(sqlite3.connect(current / "TiMem/sessions/reading.sqlite3")) as db:
            self.assertFalse(worker.changes.plan(db, worker.lookup, ROUTE))
            self.assertFalse(worker.project_paths.plan(db, ROUTE))
            self.assertFalse(worker.project_structure.plan(db, ROUTE))
            self.assertFalse(worker.project_structure.plan(db, ROUTE, assignments=True))
        self.simulate(ok=False)
        with (current / "TiMem/sessions/worker.lock").open("rb") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            self.cli("rollback", "--sandbox", self.sandbox, ok=False)
        rollback = self.cli("rollback", "--sandbox", self.sandbox)
        self.assertEqual(rollback["state"], "rolled_back")
        self.assertEqual(current.resolve(), self.sandbox / "legacy")
        self.assertEqual(rollback["fingerprints"], source["fingerprints"])
        self.assertEqual(self.cli()["fingerprints"], source["fingerprints"])

    def test_broken_backup_and_swapped_sandbox_cannot_replace_an_active_copy(self):
        self.simulate()
        backup = self.sandbox / "legacy/TiMem/sessions/reading.sqlite3"
        with closing(sqlite3.connect(backup)) as db, db:
            db.execute("update parts set retry=0 where id='later'")
        self.cli("rollback", "--sandbox", self.sandbox, ok=False)
        self.assertEqual((self.sandbox / "current").resolve(), self.sandbox / "managed")
        self.cli("rollback", "--sandbox", self.source, ok=False)

    def test_lock_is_released_and_legacy_remains_selected_if_final_publication_fails(self):
        import migration
        with patch.object(migration, "switch", side_effect=OSError("private-configuration")):
            with self.assertRaises(OSError):
                migration.simulate(self.source, self.sandbox, TARGET)
        self.assertEqual((self.sandbox / "current").resolve(), self.sandbox / "legacy")
        self.assertEqual(self.cli()["state"], "compatible")


if __name__ == "__main__":
    unittest.main()
