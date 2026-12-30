"""Read archived L2 results through the signed search projection, using synthetic stores."""

from __future__ import annotations

import json
import shutil
import sqlite3
import subprocess
import sys
import unittest
from contextlib import closing
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import test_session_readings as fixtures

reader = fixtures.reader
worker = fixtures.worker


class RecipeCompatibility(unittest.TestCase):
    def setUp(self):
        self.fx = fixtures.Readings()
        self.addCleanup(self.fx.doCleanups)
        self.review = json.loads((worker.LIB / "session_recipe_compatibility.json").read_text())["reviews"][0]
        self.old = self.review["producer"]
        self.assertEqual(self.review["consumer"], reader.RECIPE)
        self.assertEqual(self.review["prompt"], reader.PROMPT_HASH)
        with patch.object(worker, "RECIPE", self.old):
            self.fx.setUp()
            self.fx.finish()
            self.fx.finish("b")
        with self.fx.source as db:
            db.execute("alter table kristal_items add column metadata")
            db.execute("alter table kristal_items add column deleted_ms")
            db.execute("""update kristal_items set metadata=json_object(
                'channel','agents','kind','conversation','id',substr(item_id,3),'source','Codex')""")

    def rows(self):
        return {r["key"]: r for r in self.fx.snapshot()[1]}

    def test_search_projection_preserves_provenance_without_writing(self):
        before = list(self.fx.db.iterdump())
        rows = self.rows()
        self.assertEqual(set(rows), {"a", "b"})
        self.assertEqual(rows["a"]["filter"], self.old)
        self.assertNotIn("date", rows["a"])
        self.assertEqual(rows["a"]["citations"]["U1"]["role"], "user")
        self.assertEqual(list(self.fx.db.iterdump()), before)
        self.assertEqual(list(reader.readings(self.fx.db, self.fx.inventory, self.fx.model, False)), [])
        with self.fx.db as db:
            db.execute("update sessions set recipe=? where id='b'", (worker.digest([reader.RECIPE, self.fx.model]),))
        self.assertEqual(self.rows()["b"]["filter"], reader.RECIPE)

    def test_each_old_record_requires_live_source_version_device_and_authority(self):
        for label, sql in [
            ('source', "update kristal_items set version=2 where item_id='ita'"),
            ('source', "update kristal_items set deleted_ms=1 where item_id='ita'"),
            ('source', "update kristal_items set visibility='domain' where item_id='ita'"),
            ('source', "update kristal_items set external_id='other' where item_id='ita'"),
            ('source', "update kristal_items set metadata=json_set(metadata,'$.source','Other') where item_id='ita'"),
            ('policy', "delete from studio_origins where item='a'"),
            ('db', "update sessions set recipe='unknown' where id='a'"),
            ('db', "update parts set answer=json_set(answer,'$.reused',1) where id='a'"),
            ('db', "update parts set answer=json_set(answer,'$.citations.U1.at','2026-01-01T00:00:00') where id='a'"),
            ('db', "update parts set answer=json_set(answer,'$.citations.U1.offset',-1) where id='a'"),
            ('db', "insert into parts(id,fingerprint,position) values('a','incomplete',-1)"),
        ]:
            with self.subTest(sql=sql), closing(sqlite3.connect(":memory:")) as backup:
                self.assertEqual(set(self.rows()), {"a", "b"})
                db = getattr(self.fx, label)
                db.backup(backup)
                try:
                    with db:
                        db.execute(sql)
                    self.assertEqual(set(self.rows()), {"b"})
                finally:
                    backup.backup(db)

    def test_aggregate_state_cannot_replace_authority_or_individual_checks(self):
        with self.fx.db as db:
            db.execute("update state set stamp=?", (worker.digest([self.fx.inventory.stamp, self.fx.model]),))
            db.execute("update sessions set devices='[]' where id='a'")
        self.assertEqual(set(self.rows()), {"b"})
        with self.fx.db as db:
            db.execute("delete from authority")
        self.fx.empty()

    def test_route_withdrawal_and_partial_reauthorization(self):
        self.assertTrue(self.fx.stamp())
        self.fx.route.write_text(json.dumps(dict(self.fx.binding, endpoint="b" * 64)))
        self.fx.empty()
        self.fx.route.write_text(json.dumps(self.fx.binding))
        self.assertTrue(self.fx.stamp())
        with self.fx.source as db:
            db.execute("insert into kristal_permissions values(1,'deny','item','ita',3,'local')")
        self.fx.empty()

    def test_audit_batches_revalidate_labels_and_versions_in_one_archive_scan(self):
        with self.fx.source as db:
            db.execute("create table audit(batch int)")
            db.executemany("""insert into kristal_items
                select ?, version,visibility,updated_at,?,account_domain,user_id,owner_app_id,subtype,
                json_set(metadata,'$.id',?),null from kristal_items where item_id='ita'""",
                [(f"item{i}", f"external{i}", f"session{i}") for i in range(96)])
        with self.fx.policy as db:
            db.execute("create table audit(batch int)")
        expected = self.fx.stamp()
        self.assertTrue(expected)
        statements = []
        original = reader.readonly

        def traced(path):
            db = original(path)
            db.set_trace_callback(lambda sql: statements.append(" ".join(sql.lower().split())))
            return db

        with patch.object(reader, "readonly", traced):
            for batch in range(0, 96, 32):
                with self.fx.source as db:
                    db.execute("insert into audit values(?)", (batch,))
                statements.clear()
                self.assertEqual(self.fx.stamp(), expected)
                self.assertEqual(sum("from kristal_items" in sql for sql in statements), 1)
                self.assertFalse(any("from parts" in sql or "from sessions" in sql for sql in statements))

            with self.fx.policy as db:
                db.execute("insert into audit values(1)")
            statements.clear()
            self.assertEqual(self.fx.stamp(), expected)
            self.assertFalse(any("from kristal_items" in sql for sql in statements))
            with self.fx.source as db:
                db.execute("update kristal_items set metadata=json_set(metadata,'$.source','Other') where item_id='ita'")
            self.assertNotEqual(self.fx.stamp(), expected)
            self.assertEqual(set(self.rows()), {"b"})
            with self.fx.policy as db:
                db.execute("insert into policy values('agents','off')")
            self.fx.empty()
            with self.fx.policy as db:
                db.execute("delete from policy")
            self.assertTrue(self.fx.stamp())
            self.assertEqual(set(self.rows()), {"b"})

    def test_revocation_after_the_audit_check_invalidates_a_cached_stamp(self):
        self.assertTrue(self.fx.stamp())
        with self.fx.policy as db:
            db.execute("create table audit(batch int)")
        original = reader._registry

        def revoke(connection):
            result = original(connection)
            if "agents" not in result[0]:
                with self.fx.policy as db:
                    db.execute("insert into policy values('agents','off')")
            return result

        with patch.object(reader, "_registry", side_effect=revoke):
            self.fx.empty()

    def test_bundled_manifest_works_offline_and_does_not_chain_reviews(self):
        dest = self.fx.root / "Resources/Kristal"
        dest.mkdir(parents=True)
        for name in ("session_readings.py", "story_sources.py"):
            shutil.copy(worker.LIB / name, dest / name)
        manifest = json.loads(subprocess.check_output(
            [sys.executable, "-ISB", str(worker.LIB / "session_readings.py")], timeout=10))
        code = """
import json, sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
import session_readings as reader
print(json.dumps(reader.snapshot(Path(sys.argv[2]), Path(sys.argv[3]))))
"""
        def run(config):
            (dest / "session_recipe.json").write_text(json.dumps(config))
            return json.loads(subprocess.check_output(
                [sys.executable, "-ISB", "-c", code, str(dest), str(self.fx.support), str(self.fx.archive)],
                timeout=10, env={"HOME": str(self.fx.root)}))
        self.assertEqual(run(manifest), list(self.fx.snapshot()))
        self.assertEqual(run(dict(manifest, prompt="a"*64)), ["", []])
        self.assertEqual(run(dict(manifest, recipe="b"*64)), ["", []])
        self.assertEqual(run(dict(manifest, compatibility={})), ["", []])
        chain = [dict(self.review, consumer="c" * 64), dict(self.review, producer="c" * 64)]
        self.assertEqual(run(dict(manifest, compatibility=dict(version=1, reviews=chain))), ["", []])


if __name__ == "__main__":
    unittest.main()
