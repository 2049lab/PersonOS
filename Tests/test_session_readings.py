"""The app consumes just the session worker's authorized, complete L2 results."""

from __future__ import annotations

import json
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from test_session_memory import Model, item, msg, worker

import session_readings as reader


class Readings(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.support = self.root / "support"
        self.archive = self.root / "archive"
        self.archive.mkdir()
        self.service = self.support / "Runtime/session-memory"
        self.route = self.service / "release.test/Scripts/session_memory/route.json"
        self.route.parent.mkdir(parents=True)
        (self.service / "current").symlink_to(self.route.parents[2])
        self.binding = dict(model="fictional", endpoint="a" * 64)
        self.model = "fictional/" + self.binding["endpoint"]
        self.route.write_text(json.dumps(self.binding))
        self.route.chmod(0o600)
        self.policy = sqlite3.connect(self.support / "PersonOS.sqlite3")
        self.addCleanup(self.policy.close)
        self.policy.executescript("""
            pragma journal_mode=WAL;
            create table policy(key text, value text);
            create table studio_origins(item text, device text);
            insert into studio_origins values('a','phone');
        """)
        self.source = sqlite3.connect(self.archive / "kristal.db")
        self.addCleanup(self.source.close)
        self.source.executescript("""
            pragma journal_mode=WAL;
            create table kristal_permissions(permission_id,level,scope,item_ids,updated_at,user_id);
            create table kristal_items(item_id,version,visibility,updated_at,external_id,
                                       account_domain,user_id,owner_app_id,subtype);
            insert into kristal_items values
              ('ita',1,'app',1,'exta','default','local','personos','agent.session'),
              ('itb',1,'app',1,'extb','default','local','personos','agent.session');
        """)
        self.folder = self.support / "TiMem/sessions"
        self.db = worker.open_db(self.folder)
        self.addCleanup(self.db.close)
        self.inventory = worker.state(self.support, self.archive)
        self.state = worker.digest([self.inventory.stamp, self.model])
        self.jobs = worker.reconcile(
            self.db,
            [item([msg(1, "蓝色方案用 Cedarleaf。")], key=k) for k in ("a", "b")],
            self.inventory.devices, self.state, self.model, lambda: True, access=self.inventory.access,
        )

    def finish(self, key="a"):
        job = next(job for job in self.jobs if job.key == key)
        self.assertTrue(worker.finish(self.db, job, Model(), lambda: True))

    def snapshot(self):
        return reader.snapshot(self.support, self.archive)

    def stamp(self):
        return reader.stamp(self.support, self.archive)

    def empty(self):
        self.assertEqual(self.stamp(), "")
        self.assertEqual(self.snapshot(), ("", []))

    def test_uses_identical_worker_fingerprints_and_only_complete_l2(self):
        from reading import PROMPT, digest

        self.assertEqual(worker.RECIPE, digest([
            PROMPT, worker.maas.SYSTEM, (worker.HERE / "reading.py").read_text(),
            (worker.ROOT / "Scripts/stream_stats/local_inputs.py").read_text(),
            (worker.LIB / "story_sources.py").read_text(),
        ]))
        self.empty()
        self.finish()
        stamp, rows = self.snapshot()
        self.assertTrue(stamp)
        self.assertEqual(self.stamp(), stamp)
        self.assertEqual(rows, list(worker.readings(self.db, self.inventory, self.model, True)))
        with (
            patch.object(worker, "SUPPORT", self.support),
            patch.object(worker, "ARCHIVE", self.archive),
            patch.object(worker.maas, "ROUTE", self.route),
            patch.object(worker.maas, "credentials", side_effect=AssertionError("No credentials")),
        ):
            self.assertEqual(rows, worker.query(self.db, "l2", None))
        self.assertEqual([r["key"] for r in rows], ["a"])
        self.assertIn("Cedarleaf", rows[0]["evidence"]["U1"])
        self.assertEqual(rows[0]["citations"]["U1"]["role"], "user")
        self.assertEqual(rows[0]["devices"], ["phone"])
        self.finish("b")
        self.assertNotEqual(self.stamp(), stamp)
        self.assertEqual(len(self.snapshot()[1]), 2)

    def test_part_changes_in_wal_invalidate_but_maintenance_does_not(self):
        self.finish()
        stamp = self.stamp()
        self.assertTrue(stamp)
        with self.db:
            self.db.execute("update state set checked=checked+1")
            self.db.execute("insert into service values(1,'heartbeat',1)")
        self.assertEqual(self.stamp(), stamp)
        with self.db:
            self.db.execute("update parts set answer=replace(answer,'蓝色','紫色') where id='a'")
        self.assertNotEqual(self.stamp(), stamp)
        self.assertIn("紫色", self.snapshot()[1][0]["summary"])
        with self.db:
            self.db.execute("insert into parts(id,fingerprint,position) values('a','pending',-1)")
        self.empty()

    def test_audit_and_heartbeat_during_each_projection_preserve_verified_rows(self):
        self.finish()
        expected = self.snapshot()
        self.policy.execute("create table audit(message text)")
        original = reader.readings

        def maintenance(*args):
            yield from original(*args)
            with self.policy, self.db:
                self.policy.execute("insert into audit values('test')")
                self.db.execute("update state set checked=checked+1")

        with patch.object(reader, "readings", side_effect=maintenance) as project:
            self.assertEqual(self.snapshot(), expected)
            self.assertEqual(project.call_count, 1)
            with self.db:
                self.db.execute("update state set checked=checked+1")
            self.assertEqual(self.stamp(), expected[0])

    def test_new_answer_after_raw_read_wins_and_projection_holds_no_reader_lock(self):
        self.finish()
        self.db.execute("pragma journal_mode=delete")
        self.db.execute("pragma busy_timeout=50")
        original = reader.readings

        def replace(*args):
            yield from original(*args)
            with self.db:
                self.db.execute("update parts set answer=replace(answer,'蓝色','紫色') where id='a'")

        with patch.object(reader, "readings", side_effect=replace):
            stamp, rows = self.snapshot()
        self.assertTrue(stamp)
        self.assertIn("紫色", rows[0]["summary"])
        self.assertEqual((stamp, rows), self.snapshot())

    def test_maintenance_during_every_sql_scan_preserves_complete_readings(self):
        self.finish()
        expected = self.snapshot()
        sessions = reader._sessions

        def maintenance(*args):
            yield from sessions(*args)
            with self.policy, self.db:
                self.policy.execute("insert into policy values('unrelated','on')")
                self.db.execute("update state set checked=checked+1")

        with patch.object(reader, "_sessions", side_effect=maintenance):
            self.assertEqual(self.snapshot(), expected)
        self.assertEqual(self.stamp(), expected[0])

    def test_database_busy_cannot_replace_a_verified_catalog_with_empty_rows(self):
        self.finish()
        expected = self.snapshot()
        self.db.execute("pragma journal_mode=delete")
        self.db.execute("begin exclusive")
        readonly = reader.readonly

        def impatient(path):
            db = readonly(path)
            db.execute("pragma busy_timeout=10")
            return db

        try:
            with patch.object(reader, "readonly", side_effect=impatient):
                with self.assertRaises(reader.ReadingChanged):
                    self.snapshot()
        finally:
            self.db.rollback()
        self.assertEqual(self.snapshot(), expected)

    def test_temporary_pause_requires_a_checked_empty_snapshot(self):
        self.finish()
        expected = self.snapshot()
        with self.policy:
            self.policy.execute("insert into policy values('agents','off')")
        original = reader._registry

        def resume(*args):
            inventory = original(*args)
            with self.policy:
                self.policy.execute("delete from policy where key='agents'")
            return inventory

        with patch.object(reader, "_registry", side_effect=resume):
            self.assertEqual(self.snapshot(), expected)

    def test_unstable_empty_source_is_not_a_withdrawal(self):
        with self.policy:
            self.policy.execute("insert into policy values('agents','off')")
        generation = reader._generation
        with patch.object(reader, "_generation", side_effect=lambda *args: (*generation(*args), object())):
            with self.assertRaises(reader.ReadingChanged):
                self.snapshot()
            with self.assertRaises(reader.ReadingChanged):
                self.stamp()

    def publish_timeline(self):
        self.finish()
        for name in ("timeline.enabled", "l3.enabled"):
            (self.folder / name).touch(mode=0o600)
        worker.timeline.publish(
            self.db, self.folder / "timeline.js", "a" * 64,
            [item([msg(1, "蓝色方案用 Cedarleaf。")], key=k) for k in ("a", "b")],
            worker.lookup, lambda: True,
        )

    def desktop_projection(self, conflict=None):
        import contextlib
        import io
        import textwrap

        swift = (worker.ROOT / "Mac/App/SessionReadings.swift").read_text()
        script = textwrap.dedent(swift.split('let projection = #"""', 1)[1].split('"""#', 1)[0])
        readings = reader.readings

        def changing(*args):
            yield from readings(*args)
            if conflict:
                conflict()

        output = io.StringIO()
        args = ["-", str(worker.LIB), str(self.support), str(self.archive), "Asia/Shanghai"]
        with (
            patch.object(sys, "path", list(sys.path)),
            patch.object(sys, "argv", args),
            patch.object(reader, "readings", changing),
            contextlib.redirect_stdout(output),
        ):
            exec(script, {})
        return json.loads(output.getvalue() or "{}")

    def test_desktop_projection_during_incremental_processing(self):
        """Audit and unrelated pending work can race a read. Revocations must still win."""
        self.publish_timeline()

        def concurrent():
            with self.policy, self.db:
                self.policy.execute("insert into policy values('unrelated', 'on')")
                self.db.execute("update state set checked=checked+1")

        def revoke():
            with self.policy:
                self.policy.execute("insert into policy values('agents', 'off')")

        self.assertEqual(len(self.desktop_projection()["sessions"]), 1)
        self.assertEqual(len(self.desktop_projection(concurrent)["sessions"]), 1)
        self.assertEqual(self.desktop_projection(revoke), {})

    def test_desktop_requires_current_and_published_structure_evidence(self):
        self.publish_timeline()
        session = self.desktop_projection()["sessions"][0]
        refs = [[session["id"], *session["turns"][0]]]
        method = dict(id="structure-m", kind="method", title="Test exposure", topic="Coast",
                      purpose="Photograph at dusk", steps=["Measure light", "Compare shadows"],
                      checks=["Verify exposure"], refs=refs)
        link = dict(id="structure-l", kind="serves", source="Coast", target="Album",
                    reason="Photos for an album", refs=refs)

        def publish(methods):
            worker.timeline.write(self.folder / "changes.js", "b" * 64, dict(relations=[link], methods=methods),
                                  lambda: True, variable="personosChanges")

        publish([method])
        self.assertEqual(self.desktop_projection()["methods"], [])
        with self.db:
            for table, record in (("session_structure", method), ("session_assignments", link)):
                self.db.execute(f"create table {table}(id text, version integer, state text, events text)")
                self.db.execute(f"insert into {table} values('a',1,'done',?)", (json.dumps([record]),))
        result = self.desktop_projection()
        self.assertEqual(result["methods"], [method])
        self.assertEqual(result["relations"], [link])
        publish([dict(method, title="Edited")])
        self.assertEqual(self.desktop_projection()["methods"], [])
        publish(None)
        self.assertEqual(self.desktop_projection()["relations"], [link])
        publish([method])
        with self.db:
            self.db.execute("update session_structure set version=2")
            self.db.execute("update session_assignments set state='pending'")
        result = self.desktop_projection()
        self.assertEqual(result["methods"], [])
        self.assertEqual(result["relations"], [])

    def test_stale_session_versions_devices_and_recipe_are_removed_individually(self):
        self.finish()
        self.finish("b")
        before = self.stamp()
        with self.source:
            self.source.execute("update kristal_items set version=2 where item_id='ita'")
        self.assertNotEqual(self.stamp(), before)
        self.assertEqual([r["key"] for r in self.snapshot()[1]], ["b"])
        with self.policy:
            self.policy.execute("insert into studio_origins values('b','workstation')")
        self.empty()
        with self.policy:
            self.policy.execute("delete from studio_origins where item='b'")
        with self.source:
            self.source.execute("delete from kristal_items where item_id='ita'")
        self.assertEqual([r["key"] for r in self.snapshot()[1]], ["b"])
        with self.db:
            self.db.execute("update sessions set recipe='old' where id='b'")
        self.empty()

    def test_reviewed_evidence_with_no_exact_offsets_survives_and_broken_refs_do_not(self):
        self.finish()
        self.finish("b")
        reviewed = worker.lookup(self.db, "a")
        reviewed["reused"] = True
        reviewed["claims"] = [dict(about="蓝色方案", text="暂定", refs=["U1"])]
        reviewed["signals"] = [dict(question="什么方案？", why="备选", refs=["U1"])]
        reviewed["citations"]["U1"].update(offset=None, length=None)
        with self.db:
            self.db.execute("update parts set answer=? where id='a'", (json.dumps(reviewed),))
            self.db.execute("update parts set answer=json_remove(answer,'$.evidence.U1') where id='b'")
        _, rows = self.snapshot()
        self.assertEqual([r["key"] for r in rows], ["a"])
        self.assertEqual(rows[0]["mode"], "reviewed_snapshot")
        self.assertIsNone(rows[0]["citations"]["U1"]["offset"])
        for field in ("claims", "signals", "evidence"):
            self.assertEqual(rows[0][field], reviewed[field])

    def test_non_session_writes_can_reuse_only_a_revalidated_stamp(self):
        self.finish()
        stamp = self.stamp()
        with self.policy:
            self.policy.execute("create table audit(id integer primary key)")
        with patch.object(reader, "readings", side_effect=AssertionError("Unchanged L2")):
            self.assertEqual(self.stamp(), stamp)
            with self.policy:
                self.policy.execute("insert into policy values('agents','off')")
            self.assertEqual(self.stamp(), "")

    def test_policy_permission_and_model_checks_do_not_wait_for_a_worker(self):
        self.finish()
        for name in ("agents", "local-journal:a", "restore:a"):
            self.assertTrue(self.stamp())
            with self.policy:
                self.policy.execute("insert into policy values(?,'off')", (name,))
            self.empty()
            with self.policy:
                self.policy.execute("delete from policy")
        self.route.write_text(json.dumps(dict(self.binding, model="changed")))
        self.empty()
        self.route.write_text(json.dumps(self.binding))
        self.assertTrue(self.stamp())
        with self.source:
            self.source.execute("insert into kristal_permissions values(1,'deny','item','ita',3,'local')")
        self.empty()

    def test_detached_or_unsafe_files_return_no_rows_and_are_never_created(self):
        self.finish()
        self.assertEqual(reader.snapshot(self.root / "missing", self.archive), ("", []))
        self.assertFalse((self.root / "missing").exists())
        self.route.chmod(0o644)
        self.empty()
        self.route.chmod(0o600)
        self.assertTrue(self.stamp())
        self.folder.chmod(0o755)
        self.empty()
        self.folder.chmod(0o700)
        route = self.root / "other.json"
        self.route.rename(route)
        self.empty()
        self.route.symlink_to(route)
        self.empty()
        self.route.unlink()
        route.rename(self.route)
        self.assertTrue(self.stamp())
        current = self.service / "current"
        current.unlink()
        release = self.root / "other"
        self.route.parents[2].rename(release)
        current.symlink_to(release)
        self.empty()

    def test_withdrawal_during_snapshot_never_releases_rows(self):
        self.finish()
        original = reader.readings

        def revoke(*args):
            yield from original(*args)
            with self.policy:
                self.policy.execute("insert into policy values('agents','off')")

        with patch.object(reader, "readings", side_effect=revoke):
            self.assertEqual(self.snapshot(), ("", []))
        self.empty()

    def test_bundle_needs_no_installed_code_credentials_or_third_party_modules(self):
        self.finish()
        dest = self.root / "Resources/Kristal"
        dest.mkdir(parents=True)
        for name in ("session_readings.py", "story_sources.py"):
            shutil.copy(worker.LIB / name, dest / name)
        manifest = subprocess.check_output(
            [sys.executable, "-ISB", str(worker.LIB / "session_readings.py")], timeout=10
        )
        (dest / "session_recipe.json").write_bytes(manifest)
        (self.route.parent / "worker.py").write_text("raise RuntimeError('installed code ran')")
        code = """
import sys, json
from pathlib import Path
sys.path.insert(0, sys.argv[1])
import session_readings as reader
assert not set(('worker','reading','maas','httpx','local_inputs')).intersection(sys.modules)
print(json.dumps(reader.snapshot(Path(sys.argv[2]), Path(sys.argv[3]))))
"""
        actual = subprocess.check_output(
            [sys.executable, "-ISB", "-c", code, str(dest), str(self.support), str(self.archive)],
            timeout=10, env={"HOME": str(self.root)},
        )
        self.assertEqual(json.loads(actual), list(self.snapshot()))


if __name__ == "__main__":
    unittest.main()
