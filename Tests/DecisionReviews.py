"""No user data is required to exercise the private reading surface."""

import hashlib
import json
import sqlite3
import sys
import tempfile
import unittest
from datetime import datetime
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))
from decision_reviews import review
from story_index import insight_sources, memory_axis, question_memories, read


class DecisionTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.base = Path(folder.name)
        self.path = self.base / "atlas.sqlite3"
        (self.base / "Insights").mkdir()
        self.plan = self.base / "Insights/DecisionReviews.json"
        self.conn = sqlite3.connect(self.path)
        self.addCleanup(self.conn.close)
        self.conn.executescript("""
            create table state(stamp,stats);
            insert into state values('stamp','{"formal":1}');
            create table originals(id primary key,name,at,title,body,original,note);
        """)
        events = []
        for i in range(3):
            body = "旧码头" + str(i)
            self.conn.execute(
                "insert into originals values(?,?,?,?,?,?,?)",
                (str(i), "手记", i, "出发", body, None, ""),
            )
            events.append(
                dict(
                    source=str(i),
                    start=0,
                    length=len(body),
                    at=i,
                    bound=len(body),
                    bodyHash=hashlib.sha256(body.encode()).hexdigest(),
                    hash=hashlib.sha256(body.encode()).hexdigest(),
                    label=body,
                )
            )
        self.conn.commit()
        self.row = dict(
            id="dock", events=events, pivot=1, terms=["码头"], goals=[dict(event=2)]
        )
        self.save()

    def save(self):
        self.plan.write_text(json.dumps(dict(version=1, topics=[self.row])))
        self.plan.chmod(0o600)

    def load(self, action="reviews", stamp="stamp"):
        return review(self.base, self.path, stamp, dict(action=action, id="dock"))

    def test_discovery_uses_current_sources_without_saved_readings(self):
        self.plan.unlink()
        for formal in (0, 1):
            self.conn.execute("UPDATE state SET stats=?", (json.dumps({"formal": formal}),))
            self.conn.commit()
            rows = insight_sources(self.path, "stamp", [])["steps"]
            self.assertEqual([r["source"] for r in rows], ["2", "1", "0"])
        self.assertNotIn("steps", insight_sources(self.path, "stale", []))
        self.conn.execute("DELETE FROM originals WHERE id='1'")
        self.conn.execute("UPDATE originals SET body=? WHERE id='2'", ("港" * 1200,))
        self.conn.commit()
        rows = insight_sources(self.path, "stamp", [])["steps"]
        self.assertEqual([r["source"] for r in rows], ["2", "0"])
        self.assertEqual(rows[0]["body"], "港" * 640)

    def test_paused_channels_are_filtered_before_sampling(self):
        with self.assertRaises(ValueError):
            insight_sources(self.path, "stamp", None)
        self.conn.execute("UPDATE originals SET original='private' WHERE id='1'")
        self.conn.commit()
        result = insight_sources(self.path, "stamp", ["private"])
        self.assertEqual([row["source"] for row in result["steps"]], ["2", "0"])

    def test_bound_to_current(self):
        events = self.load()["reviews"][0]["events"]
        self.assertEqual(events[2]["quote"], "旧码头2")
        self.assertEqual(len(self.load("related")["steps"]), 3)
        self.assertEqual(self.load(stamp="stale")["status"], "changed")
        self.conn.execute("update originals set body='改签' where id='1'")
        self.conn.commit()
        self.assertEqual(self.load()["reviews"], [])
        self.assertEqual(self.load("related")["steps"], [])

    def test_origin_changed_outside_snippet(self):
        self.row["events"][1].update(
            start=1, length=3, hash=hashlib.sha256("码头1".encode()).hexdigest()
        )
        self.save()
        self.conn.execute("update originals set body='旧码头1，后续' where id='1'")
        self.conn.commit()
        self.assertTrue(self.load()["reviews"])
        self.conn.execute("update originals set body='新码头1，后续' where id='1'")
        self.conn.commit()
        self.assertFalse(self.load()["reviews"])

    def traced(self):
        for i, state in enumerate(("proposed", "decided", "corrected")):
            self.row["events"][i].update(
                role="assistant" if not i else "user",
                conclusion=dict(state=state, previous=i - 1 if i else None),
            )
        self.row.update(summary="旧结论", goals=[dict(event=1, state="known", result="旧结论")])
        self.save()

    def test_review_replays_owner_changes_and_keeps_originals(self):
        self.traced()
        row, = self.load()["reviews"]
        self.assertEqual(row["current"], [2])
        self.assertEqual(row["summary"], "更正后已定 · 「旧码头2」")
        self.assertEqual(row["goals"][0]["state"], "missing")
        events = row["events"]
        self.assertEqual([e["quote"] for e in events], ["旧码头0", "旧码头1", "旧码头2"])
        self.assertEqual([e["conclusion"]["next"] for e in events], [1, 2, None])
        self.assertEqual(events[1]["conclusion"]["status"], "superseded")
        self.row["events"][2]["conclusion"]["state"] = "withdrawn"
        self.save()
        row, = self.load()["reviews"]
        self.assertEqual(row["current"], [])
        self.assertEqual(row["summary"], "已撤回 · 「旧码头2」")
        self.assertEqual(row["events"][1]["conclusion"]["state"], "decided")

    def test_parallel_owner_readings_do_not_choose_last_by_time(self):
        self.traced()
        self.row["events"][2]["conclusion"] = dict(state="decided", previous=None)
        self.save()
        row, = self.load()["reviews"]
        self.assertTrue(row["pending"])
        self.assertEqual(row["current"], [])
        self.assertEqual([e["conclusion"]["status"] for e in row["events"][1:]], ["conflict", "conflict"])
        self.assertIn("旧码头1", row["summary"])
        self.assertIn("旧码头2", row["summary"])

    def test_unreviewed_append_suspends_current_without_losing_citations(self):
        self.traced()
        self.conn.execute("update originals set body=body||'。另行通知' where id='1'")
        self.conn.commit()
        row, = self.load()["reviews"]
        self.assertTrue(row["pending"])
        self.assertEqual(row["current"], [])
        self.assertEqual(row["summary"], "证据不足 · 「旧码头2」")
        self.assertEqual(row["events"][1]["quote"], "旧码头1")

    def test_invalid_changes_cannot_revive_old_decision(self):
        self.traced()
        last = self.row["events"][-1]
        for role, state, previous in (
            ("assistant", "withdrawn", 1), ("user", "corrected", True),
            ("user", "corrected", 0), ("user", "corrected", 2),
            ("user", "corrected", None), ("user", "invented", 1),
        ):
            with self.subTest(role=role, state=state, previous=previous):
                last.update(role=role, conclusion=dict(state=state, previous=previous))
                self.save()
                self.assertEqual(self.load()["reviews"], [])
                self.assertEqual(self.load("related")["steps"], [])

    def test_removed(self):
        self.conn.execute("delete from originals where id='2'")
        self.conn.commit()
        self.assertEqual(self.load()["reviews"], [])

    def test_invalid(self):
        self.row["pivot"] = 2
        self.save()
        self.assertEqual(self.load()["reviews"], [])
        self.plan.unlink()
        self.assertEqual(self.load()["reviews"], [])

    def test_unquoted(self):
        self.conn.execute(
            "insert into originals values('5','手记',5,'新记录','新码头',null,'')"
        )
        self.conn.commit()
        rows = review(
            self.base, self.path, "stamp", dict(action="related", id="dock", mode=1)
        )["steps"]
        self.assertEqual([r["source"] for r in rows], ["5"])
        self.assertEqual(rows[0]["head"], "码头")

    def test_real_match(self):
        self.conn.execute(
            "insert into originals values('4','手记',4,'通知',?,null,'')",
            ("海" * 9000 + "新码头",),
        )
        self.conn.commit()
        hit = self.load("related")["steps"][0]
        self.assertIn("新码头", hit["body"])
        self.assertEqual(hit["source"], "4")
        self.assertGreater(hit["offset"], 0)


class StoryListTest(unittest.TestCase):
    def timeline(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        path = Path(folder.name) / "timeline.db"
        db = sqlite3.connect(path)
        self.addCleanup(db.close)
        db.executescript("""
            CREATE TABLE state(stamp,stats);
            INSERT INTO state VALUES('stamp','{}');
            CREATE TABLE originals(id TEXT PRIMARY KEY, name, at, title, body, original, note);
            INSERT INTO originals VALUES
              ('old','Hi',1,'旧资料','甲',null,''), ('live','Hi',10,'船票','乙','n1',''),
              ('late','Hi',20,'航班','丙',null,'');
            CREATE TABLE stories(id TEXT PRIMARY KEY, title, at, names, amount, mixed, kind, summary);
            INSERT INTO stories VALUES
              ('a','轮渡',20,'Hi',2,1,'thread',''), ('b','轮渡',14,'Hi',1,0,'thread',''),
              ('c','旅伴',25,'Hi',1,0,'person','同行');
            CREATE TABLE steps(story TEXT, at, body, phase, source);
            INSERT INTO steps VALUES
              ('a',5,'昨日','', 'old'), ('a',10,'登船','', 'old'), ('a',15,'出发','', 'live'),
              ('a',15,'开航','', 'live'), ('a',20,'靠岸','', 'late'), ('b',14,'码头','', 'live');
        """)
        return path

    def test_story_window_uses_step_times_for_sort_search_excerpts_and_detail(self):
        path = self.timeline()
        request = dict(action="list", mode=1, start=10, end=20)
        result = read(path, "stamp", request)["items"]
        self.assertEqual([(r["title"], r["at"]) for r in result], [("登船 · 轮渡", 15), ("码头 · 轮渡", 14)])
        self.assertFalse(read(path, "stamp", dict(request, query="靠岸"))["items"])
        hit, = read(path, "stamp", dict(request, query="登船", mode=0))["items"]
        self.assertEqual(hit["at"], 15)
        detail = dict(request, action="detail", id="a")
        self.assertEqual([r["body"] for r in read(path, "stamp", detail)["steps"]], ["登船", "出发", "开航"])
        reverse = read(path, "stamp", dict(detail, newest=True))["steps"]
        self.assertEqual([r["body"] for r in reverse], ["开航", "出发", "登船"])
        self.assertEqual(read(path, "stamp", dict(detail, newest="false"))["steps"][0]["body"], "登船")
        self.assertEqual(read(path, "stamp", dict(request, end=11))["items"][0]["amount"], 1)

    def test_originals_and_insights_filter_before_paging_but_allow_cited_originals(self):
        path = self.timeline()
        request = dict(mode=2, start=10, end=20, excluded=[])
        for action in ("list", "library", "phone_originals"):
            self.assertEqual([r["id"] for r in read(path, "stamp", dict(request, action=action))["items"]], ["live"])
        original = read(path, "stamp", dict(request, action="detail", id="old"))["steps"]
        self.assertEqual(original[0]["body"], "甲")
        selected = insight_sources(path, "stamp", [], start=10, end=20)
        self.assertEqual([r["source"] for r in selected["steps"]], ["live"])
        self.assertEqual(insight_sources(path, "stamp", ["n1"], start=10)["steps"][0]["source"], "late")
        self.assertEqual([r["source"] for r in insight_sources(path, "stamp", [], end=10)["steps"]], ["old"])

    def test_person_is_only_eligible_for_saved_story_by_id(self):
        path = self.timeline()

        def items(**request):
            return question_memories(path, "stamp", request, formal=True)["items"]

        self.assertEqual(items(action="saved_story", id="c")[0]["kind"], "person")
        self.assertFalse(items(action="saved_story", id="c", excluded=["Hi"]))
        self.assertFalse(items(action="saved_story", query="旅伴"))
        self.assertFalse(items(action="question", id="c"))
        self.assertFalse(items(action="question", query="旅伴"))

    def test_axis_clips_spans_and_only_follows_visible_matter_ids(self):
        path = self.timeline()
        self.assertEqual(memory_axis(path.with_suffix(".missing"), "stamp", formal=True), {"status": "waiting"})
        for invalid in (False, "10", float("nan"), float("inf")):
            with self.assertRaises(ValueError):
                memory_axis(path, "stamp", formal=True, start=invalid)
        db = sqlite3.connect(path)
        self.addCleanup(db.close)
        db.executescript("""
            ALTER TABLE steps ADD COLUMN child TEXT;
            UPDATE steps SET child='m' WHERE story='a' AND at=10;
            UPDATE steps SET child='other' WHERE story='a' AND at=20;
            INSERT INTO stories VALUES
              ('m','出行',11,'Hi',1,0,'matter',''), ('other','出行',11,'Hi',1,0,'matter',''),
              ('g','出行',11,'Hi',1,0,'goal',''), ('v','出行',11,'Hi',1,0,'video','');
            INSERT INTO steps VALUES
              ('m',11,'私密','', 'live',null), ('other',11,'私密','', 'live',null),
              ('g',11,'私密','', 'live','other'), ('v',11,'私密','', 'live',null),
              ('c',11,'私密','', 'live',null);
        """)
        self.assertEqual(memory_axis(path, "stale", formal=True), {"status": "changed"})
        result = memory_axis(path, "stamp", formal=True, start=10, end=20)
        self.assertEqual(result["status"], "ready")
        self.assertEqual(result["stamp"], "stamp")
        rows = {r["id"]: r for r in result["axis"]}
        self.assertEqual(set(rows), {"a", "b", "m", "other", "g", "c"})
        self.assertEqual(rows["a"], dict(id="a", title="轮渡", kind="thread", start=10, end=15, parent=None))
        self.assertEqual(rows["m"]["parent"], "a")
        self.assertIsNone(rows["other"]["parent"])
        self.assertNotIn("私密", json.dumps(result, ensure_ascii=False))
        midnight = datetime.fromtimestamp(10).replace(hour=0, minute=0, second=0).timestamp()
        self.assertEqual(result["density"], [dict(at=midnight, count=1)])

    def test_legacy_axis_keeps_recent_and_long_threads_with_bounded_daily_counts(self):
        path = self.timeline()
        db = sqlite3.connect(path)
        self.addCleanup(db.close)
        db.executescript("""
            ALTER TABLE stories DROP COLUMN kind;
            ALTER TABLE stories DROP COLUMN summary;
            CREATE INDEX originals_by_date ON originals(at DESC,id);
        """)
        db.executemany("INSERT INTO stories VALUES (?,?,?,'Hi',1,0)",
                       [(str(i), "渡" * 80, i) for i in range(50, 150)])
        db.executemany("INSERT INTO steps VALUES (?,?,'','', 'live')", [(str(i), i) for i in range(50, 150)])
        db.executemany("INSERT INTO originals VALUES (?,'Hi',?,'','',null,'')",
                       [(str(i), i * 86400) for i in range(1, 5011)])
        db.commit()
        axis = memory_axis(path, "stamp", formal=False)
        self.assertEqual(len(axis["axis"]), 48)
        self.assertTrue({"a", "149"} <= {r["id"] for r in axis["axis"]})
        self.assertTrue(all(len(r["title"]) <= 64 and r["kind"] == "thread" for r in axis["axis"]))
        self.assertEqual(len(axis["density"]), 5000)
        self.assertLess(axis["density"][0]["at"], axis["density"][-1]["at"])
        self.assertEqual(memory_axis(path, "stamp", formal=False, start=30, end=30)["axis"], [])

    def test_page_titles_use_bounded_queries_and_global_duplicates(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "stories.db"
            db = sqlite3.connect(path)
            self.addCleanup(db.close)
            db.executescript("""
                CREATE TABLE state(stamp,stats);
                INSERT INTO state VALUES('stamp','{}');
                CREATE TABLE stories(id TEXT PRIMARY KEY, title, at, names, amount, mixed);
                CREATE TABLE steps(story TEXT, at, body);
                CREATE INDEX steps_by_story ON steps(story,at);
                INSERT INTO stories VALUES
                  ('a','轮渡',100,'Hi',2,1), ('b','2025-03-02 码头',99,'Hi',2,1),
                  ('c','航线',98,'Hi',2,1), ('d','轮渡',1,'Hi',2,0);
                INSERT INTO steps VALUES
                  ('a',2,'第二条'), ('a',1,'[reference] 2025-03-02T08:30:00Z participant 首班船'),
                  ('a',1,'同一时刻'), ('b',1,'向东'), ('c',1,'保持原题');
            """)
            db.executemany("INSERT INTO stories VALUES (?,?,?, 'Hi',2,1)",
                           [(str(i), f"泊位 {i}", i) for i in range(50)])
            db.commit()
            statements = []
            db.set_trace_callback(statements.append)
            with patch("story_index.readonly", return_value=db):
                result = read(path, "stamp", dict(action="list", mode=0))
            self.assertTrue(result["more"])
            self.assertEqual(len(result["items"]), 50)
            self.assertEqual([r["title"] for r in result["items"][:3]],
                             ["首班船 · 轮渡", "向东 · 2025-03-02 码头", "航线"])
            self.assertLessEqual(len(statements), 4)


if __name__ == "__main__":
    unittest.main()
