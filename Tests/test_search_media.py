"""Gallery adapters use only fabricated, isolated databases."""

import hashlib
import json
import os
from pathlib import Path
import sqlite3
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))

from archive import RevisionChanged
import search_media


class Gallery(unittest.TestCase):
    def setUp(self):
        home = tempfile.TemporaryDirectory()
        self.addCleanup(home.cleanup)
        self.root = Path(home.name)
        self.media = self.root / "Media"
        self.media.mkdir()
        self.vision = self.root / "TiMem/vision.sqlite3"
        self.publication = self.root / "TiMem/production/video.json"
        self.publication.parent.mkdir(parents=True)
        self.publication.write_text("{}")
        env = patch.dict(os.environ, PERSONOS_MEDIA=str(self.media), PERSONOS_HOME=str(self.root))
        env.start()
        self.addCleanup(env.stop)

        def db(path, sql):
            connection = sqlite3.connect(path, isolation_level=None)
            self.addCleanup(connection.close)
            connection.executescript("PRAGMA journal_mode=WAL;" + sql)
            return connection

        self.app = db(self.root / "PersonOS.sqlite3", """
            CREATE TABLE policy(key TEXT PRIMARY KEY,value TEXT);
            CREATE TABLE media_edits(media_id TEXT PRIMARY KEY,title TEXT,note TEXT,hidden INTEGER);
            INSERT INTO media_edits VALUES ('a','Cedar','Trail',0);
        """)
        self.photos = db(self.media / "Photos.sqlite3", """
            CREATE TABLE timeline_media(id TEXT PRIMARY KEY,kind TEXT,path TEXT,duration_ms INTEGER,sha256 TEXT);
            INSERT INTO timeline_media VALUES ('a','photo','a.jpg',0,'aa'),('b','video','b.mov',30000,'bb');
        """)
        self.cache = db(self.vision, "CREATE TABLE frames(id TEXT PRIMARY KEY, sha TEXT, data TEXT);")
        self.cache.execute("INSERT INTO frames VALUES('a','aa',?)",
                           (json.dumps(dict(id="a", text="  展览\nA71 ", labels=["museum", "tree"])),))
        info = self.publication.stat()
        token = f"{info.st_ino}:{info.st_size}:{info.st_mtime_ns // 10**9}:{info.st_mtime_ns % 10**9}"
        self.cache.execute("INSERT INTO frames VALUES('b','bb',?)", (json.dumps(dict(id="b", passages=[
            dict(kind="ocr", text="火车", seconds=11.25),
            dict(kind="subtitle", text="车站", seconds=12),
            dict(kind="speech", text="铃声", seconds=21.5, publication=token),
            dict(kind="description", text="上车", seconds=15, publication=token),
            dict(kind="speech", text="未审核"), dict(kind="other", text="未知"),
        ])),))

    def rows(self):
        return {r["locator"]["id"]: r for r in search_media.rows(self.root)}

    def test_localized_scene_terms_only_affect_search_text(self):
        self.cache.execute("UPDATE frames SET data=? WHERE id='a'", (json.dumps(
            dict(id="a", labels=["cat", "future_label"], text="cat")),))
        row = self.rows()["a"]
        self.assertEqual(row["chunks"][-2], "cat")
        self.assertIn("猫", row["chunks"][-1])
        self.assertIn("future_label", row["chunks"][-1])
        self.assertEqual(row["parts"][-1], dict(label="画面分类", text="cat future_label"))

    def test_exact_locators_and_wal(self):
        first = search_media.stamp(self.root)
        a, b = (self.rows()[k] for k in "ab")
        self.assertEqual(a["item"], "gm-" + hashlib.sha256(b"a").hexdigest())
        self.assertEqual(a["locator"], dict(id="a", sha="aa"))
        self.assertTrue(0 < a["version"] <= 2**52)
        self.assertEqual([p["text"] for p in a["parts"]], ["Cedar", "Trail", "  展览\nA71 ", "museum tree"])
        self.assertEqual(len(a["chunks"]), len(a["parts"]))
        self.assertEqual([p["seconds"] for p in b["parts"]], [11.25, 12, 21.5, 15])
        self.assertEqual(b["title"], "b.mov")
        self.app.execute("INSERT INTO policy VALUES ('other','off')")
        self.assertEqual(first, search_media.stamp(self.root))
        self.app.execute("UPDATE media_edits SET note='edit'")
        self.assertNotEqual(first, search_media.stamp(self.root))
        self.assertNotEqual(a["version"], self.rows()["a"]["version"])
        self.publication.unlink()
        self.assertEqual([p["text"] for p in self.rows()["b"]["parts"]], ["火车", "车站"])
        self.assertNotEqual(b["version"], self.rows()["b"]["version"])
        self.app.execute("UPDATE media_edits SET hidden=1")
        self.assertNotIn("a", self.rows())
        self.photos.execute("UPDATE timeline_media SET sha256='replaced' WHERE id='b'")
        self.assertEqual({}, self.rows())

    def test_revoke_stale_and_paths(self):
        self.cache.execute("UPDATE frames SET data='{}' WHERE id='b'")
        self.assertNotIn("b", self.rows())
        self.photos.execute("UPDATE timeline_media SET path='../outside' WHERE id='a'")
        self.assertFalse(self.rows())
        self.photos.execute("UPDATE timeline_media SET path='a.jpg' WHERE id='a'")
        (self.media / "a.jpg").symlink_to(self.publication)
        self.assertFalse(self.rows())
        (self.media / "a.jpg").unlink()
        self.assertIn("a", self.rows())
        self.app.execute("INSERT INTO policy VALUES ('media','off')")
        self.assertFalse(self.rows())

    def test_concurrent_change(self):
        iterator = iter(search_media.rows(self.root))
        next(iterator)
        self.app.execute("INSERT INTO policy VALUES ('media','off')")
        with self.assertRaises(RevisionChanged):
            list(iterator)

    def test_legacy_cache_and_wal_updates(self):
        first = search_media.stamp(self.root)
        self.cache.execute("UPDATE frames SET data=? WHERE id='a'", (json.dumps(
            dict(id="a", passages=[], text="帧补齐", labels=["railway"])),))
        self.assertNotEqual(first, search_media.stamp(self.root))
        self.assertEqual(self.rows()["a"]["chunks"][-2:], ["帧补齐", "railway"])
        self.cache.execute("UPDATE frames SET data='{' WHERE id='a'")
        self.assertEqual(self.rows()["a"]["chunks"], ["Cedar", "Trail"])
        self.cache.execute("UPDATE frames SET data=? WHERE id='a'",
                           (json.dumps(dict(id="wrong", text="unrelated")),))
        self.assertEqual(self.rows()["a"]["chunks"], ["Cedar", "Trail"])
        self.cache.execute("DELETE FROM frames")
        self.assertEqual(set(self.rows()), {"a"})

    def test_first_read_after_last_writer_closes(self):
        for db in (self.app, self.cache, self.photos):
            db.close()
        first = search_media.stamp(self.root)
        self.assertEqual(set(self.rows()), {"a", "b"})
        self.assertEqual(first, search_media.stamp(self.root))

    def test_untrusted_database_and_publication(self):
        replacement = self.publication.with_name("new.json")
        replacement.write_text("{}")
        replacement.replace(self.publication)
        self.assertEqual(self.rows()["b"]["chunks"], ["火车", "车站"])
        journal = self.vision.with_name("vision.sqlite3-journal")
        journal.symlink_to(self.publication)
        self.assertEqual(self.rows(), {})
        journal.unlink()
        self.assertIn("a", self.rows())
        with patch.dict(os.environ, PERSONOS_MEDIA=str(self.media / "absent")):
            self.assertEqual(search_media.stamp(self.root), "")
            self.assertEqual(self.rows(), {})


if __name__ == "__main__":
    unittest.main()
