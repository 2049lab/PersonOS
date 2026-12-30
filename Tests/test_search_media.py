"""Gallery adapters use only fabricated, isolated databases."""

from contextlib import closing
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

    def test_desktop_returns_only_requested_original_evidence(self):
        from original_search import DesktopSearch

        with closing(DesktopSearch(self.root)) as worker:
            def search(term, sources=(), **changes):
                request = dict(archive=str(self.root / "archive"), limit=5, readings=False, allowed={},
                               excluded=[], term=term, sources=sources, retrieval=dict(mode="text", topK=1))
                return worker.call(dict(request, **changes))["hits"]

            self.assertFalse(search("博物馆"))
            self.assertFalse(search("博物馆", ["video"]))
            self.assertFalse(search("博物馆", {"photo": False}))
            photo, = search("博物馆", ["photo"])
            self.assertEqual(photo["kind"], "photo")
            self.assertEqual(photo["source"], dict(id="a", sha="aa", label="画面分类", text="museum tree"))
            self.assertNotIn("excerpt", photo)
            self.assertNotIn("focus", photo)
            self.assertFalse(search("博物馆", allowed={photo["item"]: photo["version"]}))
            self.assertFalse(search("博物馆", ["photo"], excluded=[photo["item"]]))
            video, = search("铃声", ["video"])
            self.assertEqual(video["kind"], "video")
            self.assertEqual(video["source"]["seconds"], 21.5)
            self.assertEqual(video["source"]["text"], "铃声")
            self.publication.unlink()
            self.assertFalse(search("铃声", ["video"]))
            frame, = search("火车", ["video"])
            self.assertEqual(frame["source"]["seconds"], 11.25)
            self.app.execute("UPDATE media_edits SET hidden=1")
            self.assertFalse(search("博物馆", ["photo", "video"]))

    def test_mixed_archive_and_gallery_preserve_scopes_and_reuse_current_evidence(self):
        import archive
        from original_search import DesktopSearch

        root = self.root / "archive"
        note = dict(id="entry", kind="journal", url="", title="Note", text="Cedar observation",
                    source="Notes", created=1780201012, updated=1780201013, attachment="",
                    tags=[], note="", html="", anchor="")
        item = archive.request(root, dict(op="put", channel="manual", capture=note))["rows"][0]["itemID"]
        with closing(DesktopSearch(self.root)) as worker:
            request = dict(archive=str(root), limit=10, readings=False, term="Cedar",
                           allowed={item: 1}, excluded=[], sources=["photo"])
            hits = worker.call(request)["hits"]
            self.assertEqual(len(hits), 2)
            photo, = [hit for hit in hits if "source" in hit]
            original, = [hit for hit in hits if hit["item"] == item]
            self.assertEqual(photo["source"]["label"], "标题")
            self.assertEqual(original["excerpt"], "Cedar observation")
            self.assertEqual(worker.call(dict(request, retrieval=dict(topK=1)))["hits"][0]["item"], photo["item"])
            self.app.execute("INSERT INTO policy VALUES ('manual','off')")
            with patch.object(search_media, "rows", side_effect=AssertionError("unexpected gallery read")):
                refreshed, = worker.call(request)["hits"]
                self.assertEqual(refreshed["item"], photo["item"])
            self.app.execute("UPDATE media_edits SET hidden=1")
            self.assertFalse(worker.call(request)["hits"])

    def test_withdrawn_between_recall_and_delivery(self):
        from original_search import DesktopSearch

        with closing(DesktopSearch(self.root)) as worker:
            recall = worker.shared.memory.context
            def withdraw(*args, **kwargs):
                matches = recall(*args, **kwargs)
                self.assertTrue(matches)
                self.app.execute("INSERT INTO policy VALUES ('media','off')")
                return matches

            with patch.object(worker.shared.memory, "context", side_effect=withdraw):
                result = worker.call(dict(archive=str(self.root / "archive"), limit=10, readings=False,
                                          term="Cedar", allowed={}, excluded=[], sources=["photo"]))
            self.assertEqual(result, dict(hits=[]))

    def test_snapshot_cannot_yield_next_local_document_after_revocation(self):
        import search_sources

        view = search_sources.snapshot(self.root, self.root / "archive", (search_media,))
        documents = view.documents(view.items)
        next(documents)
        self.app.execute("INSERT INTO policy VALUES ('media','off')")
        with self.assertRaises(RevisionChanged):
            next(documents)

    def test_withheld_frames_and_passages_do_not_reenter_through_legacy_fields(self):
        frame = dict(id="a", text="Prefix Secret view", labels=["museum"], ocr="Secret view",
                     description="Secret caption", passages=[
                         dict(kind="ocr", text="Secret view", withheld=True),
                         dict(kind="description", text="Secret caption", withheld=True),
                         dict(kind="scene", text="museum", withheld=True),
                         dict(kind="color", text="green"),
                         dict(kind="description", text="Visible caption"),
                     ])
        self.cache.execute("UPDATE frames SET data=? WHERE id='a'", (json.dumps(frame),))
        row = self.rows()["a"]
        self.assertEqual(row["chunks"], ["Cedar", "Trail", "green", "Visible caption"])
        frame.update(text="Safe view", description="Another caption", labels=["tree"])
        self.cache.execute("UPDATE frames SET data=? WHERE id='a'", (json.dumps(frame),))
        self.assertEqual(self.rows()["a"]["chunks"][-3:], ["Safe view", "Another caption", "tree 树木"])
        frame["withheld"] = True
        self.cache.execute("UPDATE frames SET data=? WHERE id='a'", (json.dumps(frame),))
        self.assertEqual(self.rows()["a"]["chunks"], ["Cedar", "Trail"])
        self.cache.execute("UPDATE frames SET data=? WHERE id='b'", (json.dumps(
            dict(id="b", withheld=True, text="Secret frame", labels=["cat"])),))
        self.assertNotIn("b", self.rows())

    def test_photo_description_and_color_use_only_visible_local_evidence(self):
        self.cache.execute("UPDATE frames SET data=? WHERE id='a'", (json.dumps(
            dict(id="a", ocr="scene text", description="footbridge", passages=[
                dict(kind="color", text="blue"), dict(kind="speech", text="unsupported"),
                dict(kind="description", text="video only", publication="stale")])),))
        row = self.rows()["a"]
        self.assertEqual(row["chunks"], ["Cedar", "Trail", "blue", "scene text", "footbridge"])
        self.assertEqual([p["label"] for p in row["parts"][-3:]], ["主色", "画面文字", "画面描述"])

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
