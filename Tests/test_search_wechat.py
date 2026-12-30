"""Exercise the same two local stores the Swift WeChat reader opens, using fake messages only."""
from __future__ import annotations

from contextlib import closing
import hashlib
import os
from pathlib import Path
import sqlite3
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "Mac/Kristal"), str(ROOT / "Hub/connectors/weflow/worker")]
import search_wechat
import wechat_sync
from archive import RevisionChanged


PIN = "a" * 64
TITLE = "青藤🧩"
BODY = " \n🧭 请周四交付设计稿。 "
CHAT = "组:9"


def sha(text):
    return hashlib.sha256(text.encode()).hexdigest()


class WeChatSource(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.support = Path(folder.name)
        self.root = self.support / "WeChat"
        self.active = self.root / PIN / "progress.sqlite3"
        self.offline = self.root / "Imported/messages.sqlite3"
        self.enabled = self.root / "enabled"
        self.connected = self.root / "connected"

    def db(self, path):
        path.parent.mkdir(parents=True, exist_ok=True)
        db = sqlite3.connect(path, isolation_level=None)
        self.addCleanup(db.close)
        return db

    def sync(self):
        db = self.db(self.active)
        wechat_sync.setup(db)
        wechat_sync.discover(db, {CHAT: (TITLE, "2", "群聊", 0)})
        db.execute("INSERT INTO messages VALUES(?, 'm', 1234, '甲', ?, 'never-read-raw')", (CHAT, BODY))
        self.connected.write_text(PIN)
        self.enabled.write_text(PIN)
        return db

    def imported(self):
        db = self.db(self.offline)
        db.executescript("""
            CREATE TABLE owner(id INTEGER PRIMARY KEY, account TEXT);
            CREATE TABLE chats(id TEXT PRIMARY KEY, title TEXT, kind INTEGER);
            CREATE TABLE messages(chat TEXT,mid TEXT,sent INTEGER,sender TEXT,body TEXT,
                                  category TEXT,direction INTEGER,PRIMARY KEY(chat,mid));""")
        db.execute("INSERT INTO owner VALUES(1,?)", (PIN,))
        db.execute("INSERT INTO chats VALUES(?,?,2)", (CHAT, TITLE))
        db.execute("INSERT INTO messages VALUES(?,'m',1234,'甲',?,'text',1)", (CHAT, BODY))
        return db

    def rows(self):
        return list(search_wechat.rows(self.support))

    def stamp(self):
        return search_wechat.stamp(self.support)

    def test_independent_identity_and_visible_fields(self):
        self.assertEqual(self.rows(), [])
        self.assertFalse(self.root.exists())
        self.sync()
        self.imported()
        rows = self.rows()
        self.assertEqual(len(rows), 2)
        self.assertEqual(len({row["item"] for row in rows}), 2)
        for row in rows:
            ref = row["locator"]
            prefix = "import/" if ref["imported"] else "sync/"
            self.assertEqual(row["item"], "wc-" + sha(prefix + PIN + "5:组:9m"))
            self.assertEqual(ref, dict(imported=ref["imported"], pin=PIN, chat=CHAT, mid="m",
                                       digest=sha(BODY), sent=1234, sha=sha("1234:10:青藤🧩3:甲" + sha(BODY))))
            self.assertEqual(row["channel"], "wechat")
            self.assertEqual(row["kind"], "wechat")
            self.assertTrue(0 < row["version"] <= 2**52)
            self.assertEqual(row["title"], TITLE)
            self.assertEqual(row["chunks"], [TITLE + " · 甲\n" + BODY])
            self.assertEqual(row["chunks"][0][row["header"]:], BODY)
            self.assertNotIn("never-read-raw", repr(row))

    def test_subscription_and_import_do_not_grant_each_other(self):
        live = self.sync()
        local = self.imported()
        for revoke, restore in (
            ("UPDATE preferences SET mode='excluded'", "UPDATE preferences SET mode='normal'"),
            ("UPDATE hi_scope SET enabled=0", "UPDATE hi_scope SET enabled=1"),
            ("UPDATE preferences SET listed=0", "UPDATE preferences SET listed=1"),
        ):
            before = self.stamp()
            live.execute(revoke)
            self.assertNotEqual(before, self.stamp())
            self.assertEqual([row["locator"]["imported"] for row in self.rows()], [True])
            live.execute(restore)
        for marker in self.connected, self.enabled:
            before = self.stamp()
            marker.unlink()
            self.assertNotEqual(before, self.stamp())
            self.assertEqual(len(self.rows()), 1)
            for invalid in ("b" * 64, PIN + "\n", "../Imported"):
                marker.write_text(invalid)
                self.assertEqual([row["locator"]["imported"] for row in self.rows()], [True])
            marker.write_text(PIN)
        local.execute("UPDATE owner SET account='unknown'")
        self.assertEqual([row["locator"]["imported"] for row in self.rows()], [False])
        live.execute("DELETE FROM messages")
        self.assertEqual(self.rows(), [])

    def test_wal_edit_versions_and_discard_interrupted_generation(self):
        db = self.sync()
        db.execute("PRAGMA journal_mode=WAL")
        db.execute("PRAGMA wal_autocheckpoint=0")
        for edit in ("UPDATE chats SET title='新标题'", "UPDATE messages SET sent=23",
                     "UPDATE messages SET sender='乙'", "UPDATE messages SET body='不同正文'"):
            before = self.stamp()
            old, = self.rows()
            db.execute(edit)
            self.assertNotEqual(self.stamp(), before)
            current, = self.rows()
            self.assertEqual(current["item"], old["item"])
            self.assertNotEqual(current["version"], old["version"])
        db.execute("INSERT INTO messages VALUES(?,'n',1234,'乙','次条','{}')", (CHAT,))
        for change in (lambda: db.execute("UPDATE messages SET sent=sent+1"), self.enabled.unlink):
            stream = search_wechat.rows(self.support)
            next(stream)
            change()
            with self.assertRaises(RevisionChanged):
                list(stream)

    def test_keyset_pages_use_batch_checks_and_never_select_raw(self):
        db = self.sync()
        size = search_wechat._BATCH * 2 + 3
        with db:
            db.execute("BEGIN")
            db.executemany("INSERT INTO messages VALUES(?, ?, 5678, '甲', ?, 'never-read-raw')",
                           ((CHAT, str(i), BODY) for i in range(size)))
        connect = search_wechat.readonly

        def restrict(path):
            db = connect(path)
            def allow(action, table, column, schema, trigger):
                if action == sqlite3.SQLITE_READ and table == "messages" and column == "raw":
                    return sqlite3.SQLITE_DENY
                return sqlite3.SQLITE_OK
            db.set_authorizer(allow)
            return db

        with patch.object(search_wechat, "readonly", restrict), \
                patch.object(search_wechat, "_generation", wraps=search_wechat._generation) as generation:
            rows = self.rows()
        self.assertEqual(len({r["item"] for r in rows}), size + 1)
        self.assertLess(generation.call_count, 20)

    def test_invalid_or_missing_source_does_not_open_another_store(self):
        self.sync()
        self.offline.parent.mkdir()
        self.offline.write_bytes(b"invalid")
        self.assertEqual(len(self.rows()), 1)
        self.enabled.unlink()
        self.enabled.symlink_to(self.connected)
        self.assertEqual(self.rows(), [])
        self.enabled.unlink()
        self.enabled.write_text(PIN)
        target = self.support / "moved"
        self.active.rename(target)
        self.active.symlink_to(target)
        self.assertEqual(self.rows(), [])

    def test_account_replacement_and_disallowed_paths(self):
        self.sync()
        self.imported()
        before = self.stamp()
        rows = self.rows()
        next_pin = "b" * 64
        self.connected.write_text(next_pin)
        self.enabled.write_text(next_pin)
        self.assertNotEqual(before, self.stamp())
        self.assertEqual(len(self.rows()), 1)
        (self.root / next_pin).symlink_to(self.active.parent, target_is_directory=True)
        self.assertEqual(len(self.rows()), 1)
        self.connected.write_text(PIN)
        self.enabled.write_text(PIN)
        self.assertEqual(self.rows(), rows)
        journal = Path(str(self.active) + "-wal")
        journal.symlink_to(self.offline)
        self.addCleanup(journal.unlink)
        self.assertEqual([row["locator"]["imported"] for row in self.rows()], [True])
        unsafe = self.support / "WeChat/.."
        self.assertEqual(search_wechat.stamp(unsafe), "")
        self.assertEqual(list(search_wechat.rows(unsafe)), [])

    def test_desktop_recall_requires_source_scope_and_current_grants(self):
        from original_search import DesktopSearch

        class Encoder:
            dim = 3
            model_id = "mock-wechat"
            installed = True

            def embed(self, texts, *, query=False, instruct=""):
                return [[1., 0., 0.] if "设计稿" in text or "蓝图" in text else [0., 1., 0.] for text in texts]

            def close(self):
                pass

        db = self.sync()
        request = dict(archive=str(self.support / "archive"), limit=10, readings=False, allowed={}, excluded=[])
        env = dict(PERSONOS_HOME=str(self.support), PERSONOS_MEDIA=str(self.support / "Media"))
        with patch.dict(os.environ, env):
            for encoder, term in [(None, "周四"), (Encoder(), "蓝图")]:
                with self.subTest(term=term), closing(DesktopSearch(self.support, embedder=encoder)) as worker:
                    db.execute("UPDATE preferences SET mode='normal'")
                    query = dict(request, term=term, sources=["wechat"])
                    self.assertFalse(worker.call(dict(request, term=term))["hits"])
                    worker.maintain(worker.snapshot(), wait=True)
                    hit, = worker.call(query)["hits"]
                    self.assertEqual(hit["source"]["text"].strip(), BODY.strip())
                    self.assertNotIn(TITLE, hit["source"]["text"])
                    spoofed = dict(request, term=term, allowed={hit["item"]: hit["version"]})
                    self.assertFalse(worker.call(spoofed)["hits"])
                    verify = dict(term="周四", context_type="original", intent="verify")
                    self.assertFalse(worker.call(dict(spoofed, **verify))["hits"])
                    [original] = worker.call(dict(query, **verify))["hits"]
                    self.assertEqual(original["item"], hit["item"])
                    db.execute("UPDATE preferences SET mode='excluded'")
                    self.assertFalse(worker.call(query)["hits"])

    def test_lexical_header_and_utf8_message_windows_are_separate(self):
        from original_search import DesktopSearch
        from search_index import raw_documents

        db = self.imported()
        body = "🌲" * 500 + "终点 Q83"
        db.execute("UPDATE messages SET body=?", (body,))
        request = dict(archive=str(self.support / "archive"), limit=5, readings=False, allowed={}, excluded=[],
                       sources=["wechat"], retrieval=dict(mode="text", topK=1))
        with closing(DesktopSearch(self.support)) as worker:
            for term in ("青藤", "甲", "Q83"):
                hit, = worker.call(dict(request, term=term))["hits"]
                self.assertEqual(hit["kind"], "wechat")
                text = hit["source"]["text"]
                self.assertIn(text, body)
                self.assertNotIn(TITLE, text)
                self.assertNotIn("excerpt", hit)
                self.assertNotIn("focus", hit)
                if term == "Q83":
                    self.assertIn("Q83", text)
            self.assertFalse(worker.call(dict(request, term="Q83", excluded=[hit["item"]]))["hits"])
            row, = raw_documents(worker.snapshot(), [hit["item"]])
            self.assertEqual(len(row["chunks"]), 2)
            self.assertTrue(all(chunk in body for chunk in row["chunks"]))

    def test_only_local_live_records_and_no_stamp_scan(self):
        db = self.imported()
        db.execute("ALTER TABLE messages ADD COLUMN deleted_ms INTEGER")
        with patch.object(sqlite3, "connect", side_effect=AssertionError("stamp opened database")):
            self.assertEqual(self.stamp(), self.stamp())
        self.assertEqual(len(self.rows()), 1)
        db.execute("UPDATE messages SET deleted_ms=123")
        self.assertEqual(self.rows(), [])


if __name__ == "__main__":
    unittest.main()
