"""Synthetic chat export, authorized snapshot, actor binding and Atlas card assembly."""

import json
import sqlite3
import sys
import tempfile
import unittest
from contextlib import closing
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))
import memory_actors as actors
import memory_atlas
import memory_attribution as decisions
from story_sources import digest


class People(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.owner = digest("synthetic-owner")
        self.base = self.root / "Hi" / self.owner
        (self.base / "Kristal").mkdir(parents=True)
        (self.base.parent / "connected").write_text(self.owner)
        self.enterContext(patch.object(actors, "support", self.root))
        self.enterContext(patch.object(actors, "folder", self.root))
        self.enterContext(patch.object(memory_atlas, "support", self.root))
        self.source = {}
        self.enterContext(patch.object(actors, "original_items", side_effect=self.authorized))
        self.progress = self.database(self.base / "progress.sqlite3", "create table eligible(chat,topic);")
        self.index = self.database(self.root / "kristal.db", """
            create table kristal_segments(segment_id,entries);
            create table kristal_segment_sources(segment_id,item_id);
            create table kristal_items(item_id,payload,metadata);
        """)
        self.rows, self.events = {}, {}

    def authorized(self, path):
        self.assertEqual(path, self.base / "Kristal")
        return self.source.values()

    def database(self, path, schema):
        db = self.enterContext(closing(sqlite3.connect(path, isolation_level=None)))
        db.executescript(schema)
        return db

    def chat(self, sid, peer, name, day=1, *, group=False, spoof=False, mention=""):
        when = f"2025-02-{day:02d}T11:00:00+08:00"
        chat = "room-" + peer
        self.progress.execute("insert into eligible values(?,'main')", (chat,))
        messages, entries, lines = [], [], []
        pos = 0
        for role, sender, label, text in (
            ("user", peer if spoof else self.owner[:32], "自己", "今天核对记录🌊" + mention),
            ("participant", peer, name, "这次核对完成。"),
        ):
            body = [dict(type="text", text=text)]
            messages.append(dict(role=role, sender=dict(id=sender, name=label), content=body, at=when, id=role))
            line = f"{when} {role} {text}"
            lines.append(line)
            end = pos + len(line) + int(role == "user")
            entries.append(dict(role=role, content=body, source=dict(locator=dict(chars=[pos, end]))))
            pos = end
        data = dict(context_info=dict(chat_type=2 if group else 1), messages=messages)
        self.source[sid] = dict(item_id=sid, version=1, payload=data, thread_id=digest(chat + "/main"),
                                kind="conversation", subtype="chat.im")
        meta = dict(item=sid, library="Hi", version=1)
        raw = "\n".join(lines)
        self.index.execute("insert into kristal_items values(?,?,?)",
                           (sid, json.dumps(dict(content=[dict(text=raw)])), json.dumps(meta)))
        self.index.execute("insert into kristal_segments values(?,?)", (sid, json.dumps(entries)))
        self.index.execute("insert into kristal_segment_sources values(?,?)", (sid, sid))
        self.rows[sid] = dict(item_id=sid, meta=meta, lib="Hi", text=raw, day=when[:10], me=["unconfirmed"],
                              start_ms=day, end_ms=day)
        people = [dict(name=mention, sid=sid, role="项目负责人")] if mention else []
        self.events[sid] = dict(refs=[sid], people=people)

    def cards(self):
        known = actors.participants(self.rows)
        people = actors.identities(self.rows, self.events, known)
        saved = json.loads(json.dumps(people))
        return list(memory_atlas.output(self.rows, read=lambda name: saved if name == "people" else {}))

    def correct(self, people):
        decisions.replace(self.root, json.dumps(dict(version=1, people=people)).encode())

    def test_same_name_different_accounts_rename_in_reverse_order(self):
        self.chat("new", "hidden-one", "云帆", 3)
        self.chat("second", "hidden-two", "林青", 2)
        self.chat("old", "hidden-one", "林青", 1)
        first, second = sorted(self.cards(), key=lambda c: -len(c["refs"]))
        self.assertEqual((first["title"], first["refs"]), ("云帆", ["old", "new"]))
        self.assertEqual({(x["name"], x["source"], x["sid"]) for x in first["aliases"]},
                         {("林青", "Hi", "old"), ("云帆", "Hi", "new")})
        self.assertEqual((second["title"], second["refs"]), ("林青", ["second"]))
        self.assertNotIn("hidden-", json.dumps([first, second]))
        self.assertNotEqual(first["unit"], second["unit"])
        self.assertNotIn(self.owner, json.dumps(first))

    def test_correction_replays_undo_splits_and_withdrawal_cannot_restore_target(self):
        self.chat("one", "first", "云舟")
        self.chat("two", "second", "云舟")
        a, b = self.cards()
        self.assertNotEqual(a["summary"], b["summary"])
        first, second = (x["aliases"][0]["account"] for x in (a, b))
        self.correct({first: {"title": "青舟"}, second: {"sameAs": first}})
        self.chat("three", "second", "新舟", 3)
        card, = self.cards()
        self.assertEqual(card["title"], "青舟")
        self.assertEqual({x["account"] for x in card["aliases"]}, {first, second})
        self.assertIn("Hi · " + first[:8] + " · 云舟", card["summary"])
        self.assertIn("Hi · " + second[:8] + " · 云舟、新舟", card["summary"])
        self.assertEqual(len(card["refs"]), 3)
        self.assertEqual(self.cards(), [card])
        self.progress.execute("delete from eligible where chat='room-first'")
        remaining, = self.cards()
        self.assertEqual((remaining["title"], remaining["refs"]), ("新舟", ["two", "three"]))
        self.progress.execute("insert into eligible values('room-first','main')")
        self.correct({})
        self.assertEqual(len(self.cards()), 2)
        self.correct({second: None})
        self.assertEqual(self.cards(), [dict(a, summary="直接对话 · 1 天 · 1 个片段")])

    def test_role_spoof_group_version_and_bad_locator_do_not_bind(self):
        self.chat("fake", "other", "林琦", spoof=True)
        self.chat("group", "third", "雨林", group=True)
        self.chat("changed", "fourth", "云岭")
        self.source["changed"]["version"] = 2
        self.chat("withdrawn", "other-peer", "青山")
        self.source["withdrawn"]["payload"]["messages"][1]["withheld"] = True
        self.chat("offset", "fifth", "小满")
        self.index.execute("""update kristal_segments set entries=json_set(entries,
            '$[1].source.locator.chars[0]',0) where segment_id='offset'""")
        self.assertEqual(self.cards(), [])
        self.assertEqual(self.rows["fake"]["me"], [])
        self.assertFalse(self.rows["group"]["direct"])

    def test_mentions_require_one_stream_and_never_assert_model_role(self):
        for room in ("first", "second"):
            self.chat(room, room, "小林", group=True, mention="晴川")
        self.assertEqual(self.cards(), [])
        self.chat("repeat", "first", "小林", 2, group=True, mention="晴川")
        card, = self.cards()
        self.assertEqual(card["refs"], ["first", "repeat"])
        self.assertIn("仅提及", card["mentions"]["first"]["role"])
        self.assertNotIn("负责人", str(card))
        self.assertFalse(card["aliases"])
        self.chat("a", "a", "晴川")
        self.chat("b", "b", "晴川")
        self.assertEqual([p["relation"] for p in self.cards()], ["直接对话"] * 2)

    def test_invalid_corrections_never_replace_a_valid_revision(self):
        a, b = digest("a"), digest("b")
        self.correct({a: None})
        with self.assertRaises(ValueError):
            self.correct({a: {"sameAs": b}, b: {"sameAs": a}})
        self.assertEqual(decisions.load(self.root)["people"], {a: None})
        path = self.root / "Insights/Attribution.json"
        self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        path.chmod(0o644)
        with self.assertRaises(PermissionError):
            decisions.load(self.root)


if __name__ == "__main__":
    unittest.main()
