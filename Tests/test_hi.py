"""Run with the packaged Kristal Python runtime and no Hi login."""
import json
import sqlite3
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))
import hi_sync as hi


def row(n, chat="room", category=1, data=None):
    return dict(id="example-" + str(n), chatId=chat, seq=str(n), category=category, type=1,
                sendTime=1780000000000 + n % 5000, creatorContactId="demo" if n % 2 else "other",
                creatorName="Example", data=json.dumps(data or {"plainText": {"text": "text " + str(n)}}))


class Feed:
    def __init__(self):
        self.head = 2**60
        self.user = "demo"
        self.calls = []
        self.pages = [[row(self.head+2), row(self.head), row(self.head+1, category=2)]]

    def account(self):
        return self.user

    def page(self, command, *args):
        args = dict(zip(args[::2], args[1::2]))
        if command == "im:recent-chats":
            return [] if "--end-pos" in args else [dict(id="room", pos=str(self.head), name="Example", chatType=2)]
        self.calls.append(args)
        return self.pages.pop(0)


class TestSync(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.feed = Feed()
        self.root = Path(self.temp.name)
        self.folder = self.root / hi.digest("demo")

    def sync(self):
        return hi.sync(self.root, hi.digest("demo"), self.feed, lambda: True, True)

    def stored(self):
        with hi.Kristal(app=hi.APP, data_dir=self.folder/"Kristal", storage="sqlite", pipeline="off",
                        llm_provider="mock", log_level="ERROR") as k:
            return [msg for item in k.items(hi.USER, purpose="test")["items"]
                    for msg in item["payload"]["messages"]]

    def test_resume(self):
        base = self.feed.head
        self.assertEqual(self.sync()["messages"], 2)
        self.feed.pages = [[row(base), row(base-1)], []]
        self.assertEqual(self.sync()["messages"], 3)
        self.assertEqual(self.feed.calls[-1]["--end-seq"], str(base))
        self.assertFalse(self.sync()["busy"])
        self.feed.head += 3
        self.feed.pages = [[row(base+4), row(base+2), row(base+3)], []]
        self.assertEqual(self.sync()["messages"], 5)
        self.assertEqual(self.feed.calls[-1]["--start-seq"], str(base+2))
        self.assertFalse(self.sync()["busy"])
        messages = self.stored()
        self.assertEqual(len(messages), 5)
        self.assertEqual({m["role"] for m in messages}, {"user","participant"})
        self.assertEqual({int(m["content"][1]["data"]["seq"]) - base for m in messages}, {-1,0,2,3,4})

    def test_retry_after_write(self):
        batch = self.feed.pages[0]
        with patch.object(hi, "commit", side_effect=sqlite3.OperationalError("interrupted")):
            with self.assertRaises(sqlite3.OperationalError):
                self.sync()
        self.feed.pages = [batch]
        self.assertEqual(self.sync()["messages"], 2)
        self.assertEqual(len(self.stored()), 2)

    def test_wrong_account(self):
        self.feed.user = "other"
        with self.assertRaises(hi.SyncIssue):
            self.sync()
        self.assertFalse(self.folder.exists())

    def test_failed_page(self):
        cached = self.feed.pages[0]
        self.feed.pages = [[row(23, "another-chat")], cached]
        self.assertEqual(self.sync()["failed"], 1)
        self.assertEqual(self.sync()["messages"], 2)
        self.assertNotIn("--start-seq", self.feed.calls[-1])

    def test_content(self):
        elements = [{"id":"a","text":{"text":"内容"}}, {"id":"b","text":{"text":"标题"}}]
        tree = {"children":[{"id":"b"},{"id":"a"}]}
        self.assertEqual(hi.extract(row(1, data={"richText":{"root":tree, "elements":elements}})), "标题内容")
        self.assertEqual(hi.extract(row(1, data={"image":{"url":"skip"}})), "[图片]")
        self.assertEqual(hi.extract(row(1, data={"markdown":{"text":"**bold**"}})), "**bold**")

    def test_new_traffic_during_backfill(self):
        with sqlite3.connect(":memory:") as db:
            hi.setup(db)
            db.executemany("INSERT INTO streams(chat, pos) VALUES(?,?)",
                           [(str(i),str(i)) for i in range(100)])
            db.execute("UPDATE streams SET high='13', checked=999999 WHERE chat='0'")
            self.assertIn("0", [s["chat"] for s, _ in hi.plan(db, 1000000)])

    def test_account_change_during_read(self):
        with patch.object(self.feed, "account", side_effect=["demo","other"]):
            with self.assertRaises(hi.SyncIssue):
                self.sync()
        with sqlite3.connect(self.folder/"progress.sqlite3") as db:
            self.assertEqual(db.execute("SELECT count(*) FROM streams").fetchone()[0], 0)
        self.assertFalse((self.folder/"Kristal").exists())

    def test_exclude_including_replies_and_resume(self):
        self.sync()
        with sqlite3.connect(self.folder / "progress.sqlite3") as db:
            db.execute("INSERT INTO streams(chat,topic) VALUES('room','topic')")
            db.execute("UPDATE preferences SET mode='excluded' WHERE id='room'")
        self.feed.head += 5
        self.feed.pages = [[row(self.feed.head)]]
        result = self.sync()
        self.assertEqual(len(self.feed.calls), 1)
        self.assertEqual(result["pending"], 0)
        self.assertEqual(len(self.stored()), 2)
        with sqlite3.connect(self.folder / "progress.sqlite3") as db:
            db.execute("UPDATE preferences SET mode='normal' WHERE id='room'")
        self.feed.pages.append([])
        self.assertEqual(self.sync()["messages"], 3)

    def test_exclude_in_flight(self):
        self.sync()
        self.feed.head += 5
        def exclude(client, stream, past):
            with sqlite3.connect(self.folder / "progress.sqlite3", timeout=0.1) as db:
                db.execute("UPDATE preferences SET mode='excluded' WHERE id='room'")
            return [row(self.feed.head)]
        with patch.object(hi, "fetch", side_effect=exclude):
            self.assertEqual(self.sync()["messages"], 2)
        self.assertEqual(len(self.stored()), 2)

    def test_account_classes_are_independent_of_display_names(self):
        with sqlite3.connect(":memory:") as db:
            hi.setup(db)
            chats = [dict(id=str(i), pos=str(9-i), chatType=1, name="Service Bot", recipientContactId=value)
                     for i, value in enumerate(["sample@bot.com", "sample@CUSTOMER.com", "sample@example.com",
                                                 "sample@bot.com.invalid", None])]
            chats.append(dict(id="5", pos="4", chatType=2, name="Service Bot", recipientContactId="x@bot.com"))
            with patch.object(self.feed, "page", return_value=chats):
                hi.discover(db, self.feed, 1000000, False)
            def entries():
                return dict(db.execute("SELECT id,kind FROM directory"))
            self.assertEqual(entries(), {"2":"1", "3":"1", "4":"1", "5":"2"})
            db.execute("UPDATE preferences SET mode='focus' WHERE id='0'")
            db.execute("INSERT INTO streams(chat,topic) VALUES('0','reply')")
            self.assertFalse(any(s["chat"] == "0" for s, _ in hi.plan(db, 1000000)))
            db.execute("UPDATE hi_scope SET enabled=(kind='service')")
            self.assertEqual(entries(), {"0":"service", "1":"service"})
            self.assertEqual(db.execute("SELECT count(*) FROM eligible").fetchone()[0], 3)
            db.execute("UPDATE hi_scope SET enabled=0")
            self.assertFalse(hi.plan(db, 1000000))
            hi.setup(db)
            self.assertFalse(entries())
            db.execute("UPDATE hi_scope SET enabled=1 WHERE kind='service'")
            self.assertEqual(db.execute("SELECT mode FROM preferences WHERE id='0'").fetchone()[0], "focus")

    def test_stop_class_during_fetch(self):
        self.sync()
        self.feed.head += 5
        def stop(client, stream, past):
            with sqlite3.connect(self.folder / "progress.sqlite3", timeout=0.1) as db:
                db.execute("UPDATE hi_scope SET enabled=0 WHERE kind='2'")
            return [row(self.feed.head)]
        with patch.object(hi, "fetch", side_effect=stop):
            self.assertEqual(self.sync()["messages"], 2)
        self.assertEqual(len(self.stored()), 2)
        with sqlite3.connect(self.folder / "progress.sqlite3") as db:
            db.execute("UPDATE hi_scope SET enabled=1 WHERE kind='2'")
        self.feed.pages = [[row(self.feed.head)]]
        self.assertEqual(self.sync()["messages"], 3)

    def test_group_priority_and_last_speech(self):
        with sqlite3.connect(":memory:") as db:
            hi.setup(db)
            db.executemany("INSERT INTO streams(chat,kind,pos) VALUES(?,'2',?)",
                           [(str(i), str(8-i)) for i in range(6)])
            hi.mark_seen(db, (str(i) for i in range(6)))
            db.execute("UPDATE preferences SET mode='focus' WHERE id='5'")
            db.execute("UPDATE preferences SET mode='excluded' WHERE id='4'")
            hi.record_speech(db, "2", [row(1),row(21,category=2)], "demo")
            hi.record_speech(db, "3", [row(19),row(20)], "demo")
            hi.record_speech(db, "3", [row(3)], "demo")
            self.assertEqual([s["chat"] for s,_ in hi.plan(db, 1000000)], ["5","3","2","0","1"])
            self.assertEqual(db.execute("SELECT spoken FROM hi_activity WHERE chat='3'").fetchone()[0],
                             row(19)["sendTime"])

    def test_focus_and_directory_lifecycle(self):
        with sqlite3.connect(":memory:") as db:
            hi.setup(db)
            now = 1000000
            def page(data, stamp):
                with patch.object(self.feed, "page", return_value=data):
                    hi.discover(db, self.feed, stamp, False)
            def chat(identifier, name="Example"):
                return dict(id=identifier, pos="40", name=name, chatType=2)
            page([chat("a"), chat("b")], now)
            page([], now+1)
            db.execute("UPDATE preferences SET mode='focus' WHERE id='b'")
            db.execute("UPDATE streams SET fresh=0,history=0,checked=?", (now,))
            self.assertEqual(hi.stats(db, now)["nextCheck"], now+60)
            changed = [dict(chat("b"),pos="44"),dict(chat("a"),pos="42")]
            with patch.object(self.feed, "page", return_value=changed) as recent:
                self.assertFalse(hi.discover(db, self.feed, now+59, False))
                recent.assert_not_called()
                self.assertTrue(hi.discover(db, self.feed, now+60, False))
                self.assertEqual([s["chat"] for s, _ in hi.plan(db, now+60)], ["b"])
                db.execute("UPDATE streams SET fresh=0,checked=?", (now+60,))
                self.assertTrue(hi.discover(db, self.feed, now+120, False))
                self.assertEqual(hi.plan(db, now+120), [])
                self.assertTrue(hi.discover(db, self.feed, now+270, False))
                self.assertEqual(hi.stats(db, now+270)["nextCheck"], now+300)
                self.assertTrue(hi.discover(db, self.feed, now+300, False))
                self.assertEqual([s["chat"] for s, _ in hi.plan(db, now+300)], ["a"])
                self.assertEqual(recent.call_count,4)
            page([chat("a")], now+hi.DAY+2)
            def listed():
                return db.execute("SELECT listed,mode FROM preferences WHERE id='b'").fetchone()
            self.assertTrue(listed()[0])
            page([], now+hi.DAY+3)
            self.assertFalse(listed()[0])
            page([chat("b", "Renamed")], now+hi.DAY+400)
            self.assertEqual(tuple(listed()), (1, "focus"))
            self.assertEqual(db.execute("SELECT title FROM directory WHERE id='b'").fetchone()[0], "Renamed")

    def test_oldest_default_chat_gets_a_turn(self):
        with sqlite3.connect(":memory:") as db:
            hi.setup(db)
            db.executemany("INSERT INTO streams(chat,kind,checked) VALUES(?,'2',?)",
                           [(str(i),i) for i in range(2*hi.BATCH)])
            hi.mark_seen(db, (str(i) for i in range(2*hi.BATCH)))
            db.execute("UPDATE preferences SET mode='focus' WHERE id!='0'")
            selected = [r["chat"] for r, _ in hi.plan(db, 1000000)]
            self.assertNotEqual(selected[0], "0")
            self.assertIn("0", selected)
            self.assertEqual(len(set(selected)), hi.BATCH)

    def test_fairness(self):
        with sqlite3.connect(":memory:") as db:
            hi.setup(db)
            db.executemany("INSERT INTO streams(chat, pos, fresh, checked) VALUES(?,?,?,?)",
                           [(str(i),str(i),int(i>0),999999) for i in range(100)])
            jobs = hi.plan(db, 1000000)
            self.assertEqual(len(jobs), hi.BATCH)
            self.assertEqual(jobs[1][0]["chat"], "0")
            self.assertTrue(jobs[1][1])


if __name__ == "__main__":
    unittest.main()
