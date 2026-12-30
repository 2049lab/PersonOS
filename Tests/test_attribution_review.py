"""End-to-end local editor using only fictional messages and disposable projections."""

import json
import sqlite3
import sys
import tempfile
import unittest
from collections import Counter
from contextlib import closing, nullcontext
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

    def publish(self, *, withdraw=False, extra=0):
        items = [self.chat(1, "peer-a", "小川"), self.chat(2, "peer-a", "青川"),
                 self.chat(3, "peer-b", "青川"), self.chat(4, "peer-c", "群聊", group=True),
                 self.chat(5, "peer-d", "冒用", spoof=True), self.chat(6, "peer-e", "隐去")]
        items[-1]["payload"]["withheld"] = True
        if withdraw:
            del items[2]
        for n in range(extra):
            item = self.chat(1, "peer-a", "青川")
            item.update(item_id=f"repeat-{n}", external_id=f"repeat-{n}")
            items.append(item)
        libraries = [("Hi", self.root / self.account / "Kristal", {"allowed"})]
        with patch("story_sources.libraries", return_value=libraries), patch("story_sources.original_items", return_value=items):
            rows = list(story_sources.inputs(self.root, self.root, Counter(), attribution=True))
        self.rows = rows
        for r in rows:
            self.assertNotIn("青川", str(list(stories.material(r))))
        story_index.publish(self.index, self.stamp.return_value, rows, None, {}, Counter())

    def call(self, action="attribution", **options):
        return stories.dispatch(self.root, self.root, self.root, None,
                                dict({"action": action, "id": getattr(self, "formal", self.stamp.return_value)}, **options))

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

    def test_delayed_split_restores_individually_edited_name(self):
        page = self.page()
        first, second = [x["id"] for x in page["people"]]
        named = self.edit(page, "rename", [second], "旧站同事")
        merged = self.edit(named, "merge", [second], first)
        changed = self.edit(merged, "rename", [first], "同学")
        self.assertEqual({p["title"] for p in changed["people"]}, {"同学"})
        self.publish()
        split = self.edit(self.page(), "split", [second])
        self.assertEqual({p["id"]: p["title"] for p in split["people"]}, {first: "同学", second: "旧站同事"})
        self.assertEqual(self.edit(split, "undo")["people"], changed["people"])
        with self.assertRaises(ValueError):
            memory_attribution.replace(self.root, json.dumps(dict(version=1, people={
                first: {"title": "同学", "sameAs": second},
                second: {"title": "旧站同事", "sameAs": first},
            })).encode())
        self.assertEqual(self.page()["people"], changed["people"])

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

    def test_project_keys_survive_resampling_and_do_not_cross_owner_accounts(self):
        view = self.page()
        ids = [row["id"] for row in view["passages"]]
        self.edit(view, "assign", ids, "同名项目甲")
        with patch("reflect_evidence.MAX_ITEMS", 1), patch("reflect_evidence.MAX_MATERIALS", 0):
            self.publish()
        with closing(sqlite3.connect(self.index)) as db:
            self.assertEqual(db.execute("select count(*) from reflection_evidence").fetchone()[0], 1)
        self.assertEqual([e["project"] for e in self.page()["passages"]], ["同名项目甲"] * 4)
        self.assertEqual(self.call("evolution", id=None)["groups"][0]["count"], 4)
        self.account = "b" * 64  # Same occurrence, external id, words and time, different Hi connection.
        self.publish()
        other = self.page()
        self.assertFalse(other["canUndo"])
        self.assertFalse(other["labels"])
        self.assertTrue(set(ids).isdisjoint(e["id"] for e in other["passages"]))
        self.assertNotIn("同名项目甲", str(self.call("evolution", id=None)))
        self.edit(other, "exclude", ids, status="invalid")
        self.account = "a" * 64
        self.publish()
        self.assertTrue(self.page()["canUndo"])
        self.assertFalse(self.edit(self.page(), "undo")["labels"])

    def test_worker_replays_reviewed_same_name_projects_and_undo_after_cache_loss(self):
        class Proposal:
            version = "fixture"
            prompts = []

            def generate(self, prompt, raw):
                self.prompts.append(prompt)
                if "候选" in json.loads(prompt.rsplit("\n", 1)[-1]):
                    row = dict(relation="延续", shared="完善观鸟路线", change="计划补充线路")
                else:
                    row = dict(question="完善观鸟路线", what="你计划为 Aurora 完善观鸟路线。",
                               relation="提出", parent=0, refs=[1])
                return json.dumps(dict(items=[row]))

        import story_reflection
        model = Proposal()
        self.enterContext(patch("timem_pursuits.WINDOW", 1))
        self.enterContext(patch("local_reflection.open_model", side_effect=lambda _: nullcontext(model)))
        self.enterContext(patch("local_reflection.version", return_value=model.version))

        def reflect():
            for _ in range(4):
                status = self.call("reflect")["status"]
                if status != "partial":
                    break
            self.assertEqual(status, "ready")
            return self.call("evolution", id=None)["reflections"]

        def tracks():
            return [item["track"] for item in reflect()]

        self.assertEqual(len(set(tracks())), 1)
        page = self.page()
        ids = [row["id"] for row in page["passages"]]
        edited = self.edit(page, "assign", ids[:2], "海滩小队")
        self.assertLess(len(self.call("evolution", id=None).get("reflections", [])), 4)
        a, b, c, d = tracks()
        self.assertEqual((a, c), (b, d))
        self.assertNotEqual(a, c)
        self.assertNotIn("海滩小队", str(model.prompts))
        (self.folder / story_reflection.CACHE).unlink()
        self.publish()
        self.assertEqual(tracks(), [a, b, c, d])
        self.edit(edited, "undo")
        self.assertEqual(len(set(tracks())), 1)

    def test_paginated_identical_quotes_are_corrected_by_occurrence_only(self):
        self.publish(extra=102)
        page = self.page()
        self.assertTrue(page["more"])
        self.assertEqual(len(page["passages"]), 100)
        tail = self.call(offset=100)["attribution"]
        self.assertFalse(tail["more"])
        self.assertEqual(len(tail["passages"]), 6)
        item = tail["passages"][-1]
        self.assertNotIn(item["id"], [r["id"] for r in page["passages"]])
        self.edit(page, "assign", [item["id"]], "North Coast")
        result = self.call(query="cOAst")["attribution"]
        self.assertEqual([r["id"] for r in result["passages"]], [item["id"]])
        self.assertTrue(result["canUndo"])
        self.assertEqual(self.call("evolution", id=None)["groups"][0]["count"], 1)
        self.edit(result, "undo")
        self.assertFalse(self.call(query="coast")["attribution"]["passages"])

    def test_formal_person_reader_overlays_corrections_without_rewriting_originals(self):
        view = self.page()
        one, two = view["people"]
        a, b = one["id"], two["id"]
        # Model an edition that had already merged the two accounts. Even its
        # old single card must become two again by evidence, never by title.
        atlas = self.folder / "atlas.sqlite3"
        production = self.root / "TiMem/production"
        production.mkdir()
        native = production / "atlas.db"
        with closing(sqlite3.connect(native)) as db, db:
            db.executescript("""
                create table kristal_items(item_id,metadata,owner_app_id,visibility,user_id,account_domain);
                create table kristal_memories(unit,level,end_ms,data,user_id,account_domain,memory_type);
                create table timem_review(segment_id,start_ms,end_ms,title,summary,quote,phase);
                create table kristal_segment_sources(segment_id,item_id);
            """)
            evidence = {}
            for r in self.rows[:3]:
                sid = r["origin"]["item"]
                _, alias, at, _, quote = r["contacts"][0]
                evidence[sid] = dict(quote=quote, role="")
                db.execute("insert into kristal_items values(?,?,'personos','app','local','default')",
                           (sid, json.dumps(r["origin"])))
                db.execute("insert into timem_review values(?,?,?,?,?,?,?)",
                           (sid, at * 1000, at * 1000, alias, quote, quote, "discussion"))
                db.execute("insert into kristal_segment_sources values(?,?)", (sid, sid))
            for key, relation in ((a[:44], "直接对话"), ("mention", "同名提及")):
                body = dict(title="青川", summary="旧分组", relation=relation, mentions=evidence)
                card = dict(hits=[dict(segments=list(evidence))], interpretation=body)
                db.execute("insert into kristal_memories values(?,'person',1,?,'local','default','timem')",
                           ("person:" + key, json.dumps(card)))
        original = native.read_bytes()
        self.formal = story_sources.digest(self.stamp.return_value + story_atlas.revision(production))
        story_atlas.publish(atlas, production, self.formal, self.rows)
        projection = atlas.read_bytes()

        def read(**kw):
            action = kw.pop("action", "detail" if "id" in kw else "list")
            return self.call(action, mode=4, **dict({"id": None}, **kw))

        self.assertEqual(self.page(), view)
        self.assertEqual(len(read()["items"]), 3)
        joined = self.edit(view, "merge", [b], a)
        renamed = self.edit(joined, "rename", [a], "同行者")
        self.assertEqual({x["title"] for x in read()["items"]}, {"同行者", "青川"})
        card, = read(query="同行者")["items"]
        self.assertEqual(card["amount"], 3)
        self.assertIn("Hi · " + a[:8] + " · 青川", card["summary"])
        self.assertIn("Hi · " + b[:8] + " · 小川、青川", card["summary"])
        self.assertEqual(read(id=card["id"], action="saved_story")["items"][0]["title"], "同行者")
        self.assertFalse(read(id=card["id"], action="saved_story", excluded=["Hi"])["items"])
        self.assertEqual(len(read(id=card["id"])["steps"]), 3)
        self.assertEqual(len(read(id=card["id"], start=one["evidence"][0]["at"])["steps"]), 1)
        self.edit(renamed, "split", [b])
        self.assertEqual(len(read(id=card["id"])["steps"]), 1)
        self.assertEqual(len(read(id="person:" + b[:44])["steps"]), 2)
        self.assertEqual(atlas.read_bytes(), projection)
        self.assertEqual(native.read_bytes(), original)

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
