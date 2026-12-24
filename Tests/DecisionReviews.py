"""No user data is required to exercise the private reading surface."""

import hashlib
import json
from pathlib import Path
import sqlite3
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))
from decision_reviews import review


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


if __name__ == "__main__":
    unittest.main()
