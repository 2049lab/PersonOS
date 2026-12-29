"""Exercise both disposable projections using only fictional, independently dated turns."""
from collections import Counter
from contextlib import closing
from datetime import datetime, timedelta, timezone
import json
from pathlib import Path
import sqlite3
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))
import stories
import story_atlas
import story_index
from story_sources import readonly


QUOTE = "我想把 Aurora 做成一个可以离线使用的工具"
START = datetime(2023, 1, 1, tzinfo=timezone.utc)


def day(number):
    return START + timedelta(days=number)


def row(index, day_number, *, prefix="", quote=QUOTE):
    key = str(index)
    stamp = day(day_number).isoformat()
    return dict(external="indexed-" + key, sub="doc", at=START.isoformat(),
                origin=dict(library="PersonOS", item="item-" + key, version=1, subtype="agent.session",
                            title="Aurora", original="local-" + key),
                text=prefix + quote, turns=[],
                owner_turns=[dict(id="turn-0", at=stamp, text=quote, start=len(prefix))])


def event(reply):
    return reply["groups"][0]["stages"][0]["events"][0]


class Evolution(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name)
        self.engine = self.base / "TiMem" / "engine"
        self.engine.mkdir(parents=True)
        self.production = self.engine.parent / "production"
        self.signature = self.enterContext(patch("stories.signature", return_value="current"))

    def publish(self, rows, *, formal=False):
        if formal:
            if not self.production.exists():
                self.production.mkdir()
                with closing(sqlite3.connect(self.production / "atlas.db")) as db:
                    db.executescript("""
                        create table kristal_items(item_id,metadata,owner_app_id,visibility,user_id,account_domain);
                        create table kristal_memories(unit,level,end_ms,data,user_id,account_domain,memory_type);
                        create table timem_review(segment_id,start_ms,end_ms,title,summary,quote,phase);
                        create table kristal_segment_sources(segment_id,item_id);
                    """)
            stamp = stories.digest(self.signature.return_value + story_atlas.revision(self.production))
            story_atlas.publish(self.engine / "atlas.sqlite3", self.production, stamp, rows)
        else:
            with patch("story_index.records", return_value=[]):
                story_index.publish(self.engine / "index.sqlite3", self.signature.return_value, rows, None, {}, Counter())

    def call(self, action="evolution", **kwargs):
        return stories.dispatch(self.base, self.base, self.base, None, dict(action=action, **kwargs))

    def test_original_mapping_turn_dates_and_withdrawal(self):
        for formal in (False, True):
            with self.subTest(formal=formal):
                prefix = QUOTE + "🌍" * (16000 - len(QUOTE))
                owner = row(1, 10, prefix=prefix)
                hidden = row(2, 10)
                del hidden["owner_turns"]
                self.signature.return_value = "first"
                self.publish([owner, hidden, row(3, 20)], formal=formal)
                reply = self.call(start=day(10).timestamp(), end=day(20).timestamp(), query="Aurora")
                self.assertEqual(set(reply), {"status", "stamp", "groups", "more"})
                self.assertEqual(reply["status"], "ready")
                self.assertEqual(len(reply["groups"]), 1)
                item = event(reply)
                self.assertEqual(item["source"], "indexed-1")
                self.assertEqual(item["name"], "AI 会话")
                self.assertEqual(item["at"], day(10).timestamp())
                self.assertEqual(reply["groups"][0]["count"], 1)
                self.assertEqual(item["original"], "local-1")
                self.assertEqual(item["offset"], 2)
                self.assertEqual(set(item), {"id", "source", "name", "kind", "quote", "horizon",
                                             "at", "offset", "original"})
                page = self.call("detail", mode=2, id=item["source"], offset=item["offset"])
                self.assertEqual(page["steps"][0]["body"], QUOTE)
                self.assertFalse(self.call(query="unrelated")["groups"])
                self.assertFalse(self.call(end=day(10).timestamp())["groups"])
                self.signature.return_value = "withdrawn"
                self.assertEqual(self.call(), {"status": "changed"})
                self.publish([hidden], formal=formal)
                self.assertFalse(self.call()["groups"])

    def test_group_paging_and_concurrent_change(self):
        self.publish([row(i, i, quote=QUOTE.replace("Aurora", f"Aurora{i:03d}")) for i in range(61)])
        pages = [self.call(offset=i) for i in (0, 30, 60)]
        self.assertEqual([len(p["groups"]) for p in pages], [30, 30, 1])
        self.assertEqual([p["more"] for p in pages], [True, True, False])
        ids = [g["stages"][0]["events"][0]["source"] for p in pages for g in p["groups"]]
        self.assertEqual(len(set(ids)), 61)
        self.signature.side_effect = ["current", "changed"]
        self.assertEqual(self.call(), {"status": "changed"})

    def test_intentions_are_grouped_before_paging(self):
        intentions = [row(i, i, quote=QUOTE.replace("Aurora", f"Aurora{i:03d}")) for i in range(31)]
        changes = [row(i, i, quote=f"我暂停 Aurora{i:03d} 的试验") for i in range(31, 61)]
        self.publish(intentions + changes)
        self.assertEqual(len(self.call(offset=60)["groups"]), 1)
        first = self.call(mode=3, query="Aurora")
        last = self.call(mode=3, query="Aurora", offset=30)
        self.assertTrue(first["more"])
        self.assertEqual(len(first["groups"]), 30)
        self.assertFalse(last["more"])
        self.assertEqual(len(last["groups"]), 1)
        self.assertTrue(all(g["stages"][0]["events"][0]["kind"] == "意向"
                            for g in first["groups"] + last["groups"]))

    def test_real_directions_keep_the_two_exact_sentence_positions(self):
        item = row(9, 10, prefix="🌍" * (8000 - len(QUOTE) - 2), quote=QUOTE + "。 " + QUOTE + "。")
        item["origin"]["original"] = None
        self.publish([item])
        with closing(readonly(self.engine / "index.sqlite3")) as db:
            self.assertEqual(db.execute("select page from evolution order by page").fetchall(), [(0,), (1,)])
        reply = self.call(query="Aurora")
        self.assertEqual(reply["groups"][0]["title"], "Aurora")
        self.assertNotIn("original", event(reply))
        self.assertNotIn("terms", event(reply))
        self.assertEqual(event(reply)["source"], item["external"])

    def test_metadata_for_grouping_only_and_one_lookup_across_stages(self):
        rows = [row(i, i * 24) for i in range(35)]
        self.publish(rows)
        statements = []
        db = readonly(self.engine / "index.sqlite3")
        stored = json.loads(db.execute("select payload from evolution limit 1").fetchone()[0])
        self.assertIn("Aurora", stored["terms"])
        db.set_trace_callback(statements.append)
        with patch("story_evolution.readonly", return_value=db):
            reply = self.call()
        events = [item for stage in reply["groups"][0]["stages"] for item in stage["events"]]
        self.assertEqual(len(events), 35)
        self.assertTrue(all("terms" not in item and item["offset"] == 0 for item in events))
        self.assertLessEqual(len(statements), 4)

    def test_invalid_or_ambiguous_anchors_do_not_link_to_another_speaker(self):
        bad = row(1, 10, prefix="Other speaker: ")
        bad["owner_turns"][0]["start"] = 0
        repeated = row(2, 10, prefix=QUOTE + "🌍" * 8000)
        del repeated["owner_turns"][0]["start"]
        self.publish([bad, repeated])
        self.assertFalse(self.call()["groups"])

    def test_failed_build_never_replaces_previous_snapshot(self):
        self.assertEqual(self.call(), {"status": "waiting"})
        self.publish([row(1, 100)])
        with patch("timem_directions.observe", side_effect=ValueError("interrupted")), self.assertRaises(ValueError):
            self.publish([row(2, 200)])
        self.assertEqual(event(self.call())["source"], "indexed-1")


if __name__ == "__main__":
    unittest.main()
