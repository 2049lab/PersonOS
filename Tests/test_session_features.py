"""Exercise the local L1 cache and report against synthetic, authorized sessions."""

from __future__ import annotations

import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_session_memory import item, msg, worker

features = worker.features


class SessionFeaturesTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.db = worker.open_db(Path(folder.name))
        self.addCleanup(self.db.close)
        self.a = item([msg(1, "请检查 demo.py"), msg(2, "已检查", "assistant")])
        self.b = item([msg(1, "需要改动吗？")], key="b")
        self.b["metadata"]["source"] = "ChatGPT"
        self.sync()
        self.refresh()

    def sync(self):
        self.items = {obj["external_id"]: obj for obj in (self.a, self.b)}
        self.inventory = worker.Inventory(
            "grants",
            {},
            set(),
            {
                obj["item_id"]: (obj["version"], "app", 1, external)
                for external, obj in self.items.items()
            },
        )
        worker.reconcile(
            self.db,
            self.items.values(),
            {},
            "scope",
            "test",
            lambda: True,
            access=self.inventory.access,
        )

    def refresh(self):
        features.refresh(
            self.db,
            self.inventory,
            lambda ids: [self.items[k] for k in ids],
            lambda: self.inventory,
        )

    def test_assistant_edit_skips_snapshot_and_mining(self):
        before = features.report(self.db)
        self.a["payload"]["messages"][1] = msg(2, "已更新", "assistant")
        self.a["version"] += 1
        self.sync()
        self.assertFalse(features.pending(self.db, self.inventory.access))
        with patch.object(features.stream_stats, "one") as mine:
            features.refresh(
                self.db,
                self.inventory,
                lambda _: self.fail("reopened"),
                lambda: self.inventory,
            )
            mine.assert_not_called()
        self.assertEqual(features.report(self.db), before)
        self.assertEqual(worker.lookup(self.db, "a")["item_version"], 2)

    def test_user_structure_invalidates_source_and_union_with_current_versions(self):
        # Both file names disappear in the normalized text. Their suffix signals differ.
        previous = self.a
        self.a = item([msg(1, "请检查 demo.swift")], version=2)
        self.sync()
        dirty = features.pending(self.db, self.inventory.access)
        self.assertEqual(set(dirty), {"Codex", "ai_all"})
        self.assertEqual(dirty["ai_all"][1], {"ita": 2, "itb": 1})
        features.refresh(
            self.db,
            self.inventory,
            lambda _: [previous, self.b],
            lambda: self.inventory,
        )
        self.assertEqual(features.report(self.db), {"state": "refreshing"})
        self.refresh()
        result = features.report(self.db)
        signals = result["samples"]["Codex"]["code"]["signals"]
        self.assertIn(".swift", {signal["label"] for signal in signals})
        self.assertEqual(result["ai_all"]["rows"], 2)

    def test_fingerprint_tracks_authored_turns_room_and_counts(self):
        prompt, reply = self.a["payload"]["messages"]
        stamp = features.input_fingerprint(self.a)
        self.assertRegex(stamp, r"^[0-9a-f]{64}$")
        replay = item([reply, prompt, prompt])
        self.assertEqual(stamp, features.input_fingerprint(replay))
        for changed in (
            item([dict(prompt, id="other")]),
            item([msg(1, "请检查 demo.py", day=1)]),
            item([prompt, msg(3, "[图片]")]),
            item([prompt, msg(1, "冲突版本")]),
            dict(self.a, external_id="another-room"),
            dict(self.a, metadata=dict(self.a["metadata"], source="ChatGPT")),
        ):
            self.assertNotEqual(stamp, features.input_fingerprint(changed))

    def test_legacy_row_falls_back_to_version_and_access_still_invalidates(self):
        self.db.execute(
            "update sessions set reading=json_remove(reading,'$.l1_fingerprint')"
        )
        self.refresh()
        self.assertFalse(features.pending(self.db, self.inventory.access))
        self.db.execute("update sessions set version=2 where id='a'")
        self.assertEqual(set(features.pending(self.db, "grants")), {"Codex", "ai_all"})
        self.assertEqual(
            set(features.pending(self.db, "changed")), {"Codex", "ChatGPT", "ai_all"}
        )

    def test_legacy_row_gets_private_fingerprint_on_next_sync(self):
        self.db.execute(
            "update sessions set reading=json_remove(reading,'$.l1_fingerprint')"
        )
        self.sync()
        saved = dict(
            self.db.execute(
                "select item,json_extract(reading,'$.l1_fingerprint') from sessions"
            )
        )
        for obj in self.items.values():
            self.assertEqual(saved[obj["item_id"]], features.input_fingerprint(obj))
            record = worker.lookup(self.db, obj["metadata"]["id"])
            self.assertNotIn("l1_fingerprint", record)

    def test_report_audits_cached_scopes_together(self):
        report = features.report(self.db)
        self.assertGreater(report["audit"]["checks"], 0)
        self.db.execute(
            "update features set data=json_set(data,'$.rows',9) where source='ai_all'"
        )
        with self.assertRaises(ValueError):
            features.report(self.db)


if __name__ == "__main__":
    unittest.main()
