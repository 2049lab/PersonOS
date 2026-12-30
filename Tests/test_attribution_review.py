"""End-to-end local editor using only fictional messages and disposable projections."""

import json
import sqlite3
import sys
import tempfile
import unittest
from collections import Counter
from contextlib import closing
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))
import memory_attribution
import stories
import story_atlas
import story_index
import story_sources


class Review(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.folder = self.root / "TiMem/engine"
        self.folder.mkdir(parents=True)
        self.index = self.folder / "index.sqlite3"
        self.account = "a" * 64
        self.stamp = self.enterContext(patch("stories.signature", return_value="edition"))
        self.enterContext(patch("story_index.records", return_value=[]))
        self.publish()

    def chat(self, n, peer, alias, group=False, spoof=False):
        at = f"2025-03-0{n}T09:22:00+08:00"
        key = f"note-{n}"
        messages = [dict(id="one", role="user", at=at, sender=dict(id=peer if spoof else self.account[:32]),
                         content=[dict(text=f"我计划为 Aurora 完善第{n}条观鸟路线。")]),
                    dict(id="two", role="participant", at=at, sender=dict(id=peer, name=alias),
                         content=[dict(text=f"请核对第{n}条路线。")])]
        return dict(item_id=key, external_id=key, version=1, occurred_at=at, thread_id="allowed",
                    kind="conversation", subtype="chat.im",
                    payload=dict(messages=messages, context_info=dict(chat_type=2 if group else 1)))

    def publish(self, *, withdraw=False):
        items = [self.chat(1, "peer-a", "小川"), self.chat(2, "peer-a", "青川"),
                 self.chat(3, "peer-b", "青川"), self.chat(4, "peer-c", "群聊", group=True),
                 self.chat(5, "peer-d", "冒用", spoof=True)]
        if withdraw:
            del items[2]
        libraries = [("Hi", self.root / self.account / "Kristal", {"allowed"})]
        with patch("story_sources.libraries", return_value=libraries), patch("story_sources.original_items", return_value=items):
            rows = list(story_sources.inputs(self.root, self.root, Counter(), attribution=True))
        for r in rows:
            self.assertNotIn("青川", str(list(stories.material(r))))
        story_index.publish(self.index, self.stamp.return_value, rows, None, {}, Counter())

    def call(self, action="attribution", **options):
        return stories.dispatch(self.root, self.root, self.root, None,
                                dict({"action": action, "id": self.stamp.return_value}, **options))

    def page(self):
        return self.call()["attribution"]

    def edit(self, page, operation, ids=(), value=None, status="ready"):
        response = self.call(attribution=dict(revision=page["revision"], operation=operation,
                                              ids=list(ids), value=value))
        self.assertEqual(response["status"], status)
        return response.get("attribution")

    def test_merge_reopen_evidence_split_persistent_undo_and_reset(self):
        initial = self.page()
        a, b = initial["people"]
        self.assertEqual(a["title"], b["title"])
        self.assertEqual([e["alias"] for e in b["evidence"]], ["青川", "小川"])
        quote = b["evidence"][-1]
        detail = self.call("detail", mode=2, id=quote["source"], offset=quote["offset"])
        self.assertIn(quote["quote"], detail["steps"][0]["body"])
        a, b = a["id"], b["id"]
        renamed = self.edit(initial, "rename", [a], "海边的青川")
        merged = self.edit(renamed, "merge", [b], a)
        self.assertEqual({x["title"] for x in merged["people"]}, {"海边的青川"})
        self.assertEqual({x["parent"] for x in merged["people"]}, {a})
        self.publish()
        self.assertEqual(self.page(), merged)
        separate = self.edit(merged, "split", [b])
        self.assertEqual({x["parent"] for x in separate["people"]}, {a, b})
        self.assertEqual(self.edit(self.page(), "undo")["people"], merged["people"])
        again = self.edit(self.page(), "split", [b])
        self.assertEqual(self.edit(again, "reset", [a])["people"], initial["people"])
        saved = (self.root / "Insights/Attribution.json").read_text()
        for private in ("peer-a", "peer-b", "路线"):
            self.assertNotIn(private, saved)

    def test_isolation_stale_write_invalid_scope_and_withdrawal(self):
        view = self.page()
        first, second = [x["id"] for x in view["people"]]
        self.edit(view, "merge", [first], first, "invalid")
        self.edit(view, "assign", [first], "错误项目", "invalid")
        self.edit(view, "merge", [second], first)
        self.edit(view, "rename", [first], "过期", "changed")
        self.publish(withdraw=True)
        remaining = self.page()
        self.assertEqual(remaining["people"][0]["parent"], second)
        self.assertFalse(remaining["canUndo"])
        self.edit(remaining, "undo", status="invalid")
        self.account = "b" * 64
        self.publish()
        self.assertTrue({first, second}.isdisjoint(x["id"] for x in self.page()["people"]))
        self.stamp.return_value = "another"
        self.assertEqual(self.call()["status"], "changed")

    def test_split_same_named_project_recomputes_without_model_and_undo_restores(self):
        before = self.page()
        rows = before["passages"]
        self.assertEqual(len(rows), 4)
        keys = [e["id"] for e in rows]
        left = self.edit(before, "assign", keys[:2], "海岸路线")
        both = self.edit(left, "assign", keys[2:], "湖区路线")
        def groups(**kw):
            return self.call("evolution", id=None, **kw)["groups"]
        result = groups()
        self.assertEqual([(g["title"], g["count"]) for g in result], [("海岸路线", 2), ("湖区路线", 2)])
        self.assertEqual([g["title"] for g in groups(query="湖区")], ["湖区路线"])
        self.assertEqual(groups(end=rows[2]["at"])[0]["count"], 1)
        self.publish()
        self.assertEqual(groups(), result)
        hidden = self.edit(both, "exclude", keys[:2])
        self.assertEqual([g["title"] for g in groups()], ["湖区路线"])
        self.edit(hidden, "undo")
        self.assertEqual(groups(), result)
        self.edit(self.page(), "automatic", keys)
        self.assertTrue(all(g["state"] != "已校正" for g in groups()))

    def test_formal_person_reader_overlays_corrections_without_rewriting_originals(self):
        view = self.page()
        one, two = view["people"]
        a, b = one["id"], two["id"]
        # Model an edition that had already merged the two accounts. Even its
        # old single card must become two again by evidence, never by title.
        atlas = self.folder / "atlas.sqlite3"
        with closing(sqlite3.connect(self.index)) as source, closing(sqlite3.connect(atlas)) as db, db:
            source.backup(db)
            db.executescript("""
                drop table stories;
                drop table steps;
                create table stories(id text primary key,kind text,title text,summary text,names text,
                                     at real,amount int,mixed int);
                create table steps(story text,at real,phase text,body text,source text,locator text,
                                   child text,head text);
                insert into stories values('person:old','person','青川','旧分组','直接对话',1,3,0);
                insert into stories values('person:mention','person','青川','仅提及','同名提及',1,1,0);
                insert into steps select 'person:old',at,'',quote,source,'直接对话',null,alias
                    from attribution_contacts;
            """)
            db.execute("update stories set id=? where id='person:old'", ("person:" + a[:44],))
            db.execute("update steps set story=? where story='person:old'", ("person:" + a[:44],))
        original = atlas.read_bytes()

        def read(**kw):
            return story_atlas.read(atlas, "edition", dict(mode=4, **kw))

        self.assertEqual(len(read()["items"]), 3)
        joined = self.edit(view, "merge", [b], a)
        renamed = self.edit(joined, "rename", [a], "同行者")
        self.assertEqual({x["title"] for x in read()["items"]}, {"同行者", "青川"})
        card, = read(query="同行者")["items"]
        self.assertEqual(card["amount"], 3)
        self.assertEqual(read(id=card["id"], action="saved_story")["items"][0]["title"], "同行者")
        self.assertFalse(read(id=card["id"], action="saved_story", excluded=["Hi"])["items"])
        self.assertEqual(len(read(id=card["id"])["steps"]), 3)
        self.assertEqual(len(read(id=card["id"], start=one["evidence"][0]["at"])["steps"]), 1)
        self.edit(renamed, "split", [b])
        self.assertEqual(len(read(id=card["id"])["steps"]), 1)
        self.assertEqual(len(read(id="person:" + b[:44])["steps"]), 2)
        self.assertEqual(atlas.read_bytes(), original)

    def test_edited_body_and_stale_stamp_cannot_receive_a_correction(self):
        page = self.page()
        e = page["passages"][0]
        with closing(sqlite3.connect(self.index)) as db, db:
            db.execute("update originals set body='changed' where id=?", (e["source"],))
        self.edit(page, "assign", [e["id"]], "项目", "invalid")
        self.assertNotIn(e["id"], [r["id"] for r in self.page()["passages"]])
        self.stamp.side_effect = ["edition", "revoked", "revoked"]
        response = self.call(id="edition", attribution=dict(operation="rename", revision=page["revision"],
                             ids=[page["people"][0]["id"]], value="新称呼"))
        self.assertEqual(response["status"], "changed")
        self.assertFalse(memory_attribution.load(self.root))


if __name__ == "__main__":
    unittest.main()
