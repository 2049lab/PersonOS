"""Exercise import separation, directions and account scope with fictional mirrors."""
from __future__ import annotations

import json
import sqlite3
import sys
import tempfile
import unittest
from contextlib import closing
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wechat


class WeChatScope(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.support = Path(tmp.name).resolve()
        root = self.support / "WeChat"
        folder = root / ("a"*64)
        folder.mkdir(parents=True)
        self.pin = root / "connected"
        self.pin.write_text(folder.name)
        (root / "Imported").mkdir()
        with closing(sqlite3.connect(root / "Imported/messages.sqlite3")) as db:
            db.executescript("""
                CREATE TABLE chats(id TEXT);
                CREATE TABLE messages(body TEXT);
                INSERT INTO chats VALUES('d');
                INSERT INTO messages VALUES('should not appear');
            """)
        self.path = folder / "progress.sqlite3"
        with closing(sqlite3.connect(self.path)) as db, db:
            db.executescript("""
                CREATE TABLE chats(id TEXT,kind TEXT,enabled INT);
                CREATE VIEW eligible AS SELECT id,kind FROM chats WHERE enabled;
                CREATE TABLE messages(chat TEXT, mid TEXT, sent INTEGER, raw TEXT);
                INSERT INTO chats VALUES('d','1',1),('g','2',1),('x','1',0),('z','service',1),('e','2',1);
            """)
            rows = [('d', 1, 1, 'text'), ('d', 2, 2, 'text'), ('g', 2, 2, 'text'),
                    ('d', 3, 0, 'text'), ('g', 4, 2, 'quote'), ('x', 5, 2, 'text'),
                    ('z', 6, 2, 'text'), ('g', 7, 1, 'text')]
            for chat, mid, direction, kind in rows:
                raw = dict(direction=direction, kind=kind, conversationId=chat, sentAtUnixMs=3000,
                           id=str(mid) if mid != 7 else 'mismatch', text="hello", senderName="我")
                db.execute("insert into messages values(?,?,?,?)", (chat,str(mid),3000,json.dumps(raw)))

    def test_scope_direction_and_import_counts(self):
        stamp, streams, count = wechat.read(self.support)
        self.assertEqual(count["imported"], dict(chats=1, count=1))
        self.assertEqual([row[-1] for row in streams["微信单聊"]], [False, True])
        self.assertEqual(len(streams["微信群聊"]), 1)
        self.assertEqual(count["sync"]["微信群聊"]["chats"], 2)
        self.assertEqual(stamp, wechat.read(self.support, stamp_only=True)[0])
        self.assertNotIn("should not appear", str(streams))
        with closing(sqlite3.connect(self.path)) as db, db:
            db.execute("update chats set enabled=0 where id='g'")
        self.assertNotEqual(stamp, wechat.read(self.support, stamp_only=True)[0])

    def test_unlinked(self):
        self.pin.unlink()
        _, streams, info = wechat.read(self.support)
        self.assertFalse(any(streams.values()))
        self.assertNotIn("sync", info)
