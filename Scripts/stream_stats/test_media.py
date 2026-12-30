"""Use disposable metadata stores only. Never decode or persist real assets."""

from __future__ import annotations

from contextlib import closing
from datetime import datetime
import json
from pathlib import Path
import sqlite3
from tempfile import TemporaryDirectory
from unittest import TestCase
from unittest.mock import patch

if __package__:
    from . import media
else:
    import media


class MediaTests(TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name).resolve()
        self.app = root / "support"
        self.library = root / "media"
        self.registry = self.app / "PersonOS.sqlite3"
        self.index = self.library / "Photos.sqlite3"
        self.vision = self.app / "TiMem/vision.sqlite3"
        self.vision.parent.mkdir(parents=True)
        originals = self.library / "Originals"
        originals.mkdir(parents=True)
        self.execute(self.registry, """
            CREATE TABLE policy(key TEXT PRIMARY KEY, value TEXT);
            CREATE TABLE media_edits(media_id TEXT PRIMARY KEY, title TEXT, note TEXT, hidden INTEGER);
            INSERT INTO media_edits VALUES('secret-id','secret-title','secret-note',1);
        """)
        self.execute(self.index, """
            CREATE TABLE timeline_media(
                id TEXT,kind TEXT,path TEXT,local_time TEXT,utc_offset TEXT,time_source TEXT,sha256 TEXT);
            INSERT INTO timeline_media VALUES
                ('first-id','photo','Originals/first.jpg','2025-02-01T09:12:00','','exif_local','photo-sha'),
                ('second-id','photo','Originals/copy.jpg','2025-02-02T19:12:00','','file_created','photo-sha'),
                ('video-id','video','Originals/clip.mov','2025-02-03T18:00:00','','quicktime_local','video-sha'),
                ('secret-id','photo','Originals/hidden.jpg','2025-02-04T11:00:00','','exif_local','secret-sha');
        """)
        for key in ("first.jpg", "copy.jpg", "clip.mov", "hidden.jpg"):
            (originals / key).touch()
        with closing(sqlite3.connect(self.vision)) as db:
            db.execute("CREATE TABLE frames(id TEXT PRIMARY KEY,sha TEXT,data TEXT)")
            for key, sha, frame in (("first-id", "photo-sha", None), ("second-id", "old-sha", None),
                                    ("video-id", "video-sha", 1.5), ("secret-id", "secret-sha", None)):
                data = dict(frame=frame, readable=True, labels=["tree", "tree", "secret-tag"],
                            text="  secret-ocr  " if frame is None else " ")
                db.execute("INSERT INTO frames VALUES(?,?,?)", (key, sha, json.dumps(data)))
            db.commit()

    @staticmethod
    def execute(path, sql):
        with closing(sqlite3.connect(path)) as db:
            db.executescript(sql)

    def test_scope_clocks_and_metadata_only(self):
        stamp, data = media.read(self.app, self.library)
        self.assertEqual(media.read(self.app, self.library, stamp_only=True), (stamp, {}))
        self.assertNotIn("secret", json.dumps(data))
        for text in ("first-id", "first.jpg", "photo-sha", str(self.library)):
            self.assertNotIn(text, json.dumps(data))
        photos, videos = data["photos"], data["videos"]
        self.assertEqual((photos["n"], photos["distinct_bytes"], videos["n"]), (2, 1, 1))
        self.assertEqual(photos["daily"], {"2025-02-01": 1})
        self.assertEqual(photos["dated_hours"][9], 1)
        self.assertEqual(videos["dated_hours"][18], 1)
        self.assertEqual((photos["vision_n"], photos["readable"], photos["classified"]), (1, 1, 1))
        self.assertEqual(photos["labels"], {"tree": 1})
        self.assertEqual((photos["ocr"], photos["ocr_chars"], videos["ocr"]), (1, 10, 0))
        self.assertIsNone(photos["gps"])

    def test_same_instant_uses_the_same_local_day_and_hour_for_media_and_text(self):
        from measure import describe

        self.execute(self.index, """UPDATE timeline_media SET local_time='2025-02-01T02:12:00',
                                     utc_offset='+00:00',time_source='exif_with_offset' WHERE id='first-id'""")
        _, data = media.read(self.app, self.library)
        stamp = datetime.fromisoformat("2025-02-01T02:12:00+00:00")
        text = describe([(stamp.timestamp(), "room", "sample", True)], [], None)
        self.assertEqual(text["days"], data["photos"]["daily"])
        self.assertEqual(text["heat"][stamp.astimezone().weekday()], data["photos"]["dated_hours"])

    def test_missing_vision_does_not_create_cache(self):
        self.vision.unlink()
        _, data = media.read(self.app, self.library)
        self.assertEqual((data["photos"]["n"], data["photos"]["vision_n"]), (2, 0))
        self.assertFalse(self.vision.exists())

    def test_paused_source_and_unexpected_path_fail_closed(self):
        self.execute(self.registry, "INSERT INTO policy VALUES('media','off')")
        with self.assertRaises(PermissionError):
            media.read(self.app, self.library)
        self.execute(self.registry, "DELETE FROM policy")
        self.execute(self.index, "UPDATE timeline_media SET path='Photos.sqlite3' WHERE id='first-id'")
        with self.assertRaises(PermissionError):
            list(media.visible_rows(self.app, self.library))

    def test_changed_access_during_processing_discards_results(self):
        original = media._summarize

        def hide(rows):
            self.execute(self.registry, "UPDATE media_edits SET hidden=0")
            return original(rows)

        with patch.object(media, "_summarize", side_effect=hide), self.assertRaises(PermissionError):
            media.read(self.app, self.library)

    def test_row_scope_includes_frame_and_detects_original_changes(self):
        rows = list(media.visible_rows(self.app, self.library))
        self.assertEqual(len(rows), 3)
        self.assertTrue(all(not {"title", "note", "text", "labels"} & set(r) for r in rows))
        stamp = media.fingerprint(rows)
        self.assertEqual(stamp, media.fingerprint(reversed(rows)))
        self.execute(self.vision, """UPDATE frames SET data=json_set(data,'$.frame',2.0)
                                    WHERE id='video-id'""")
        self.assertNotEqual(stamp, media.fingerprint(media.visible_rows(self.app, self.library)))
        stream = media.visible_rows(self.app, self.library)
        first = next(stream)
        Path(first["path"]).write_bytes(b"changed")
        with self.assertRaises(PermissionError):
            list(stream)

    def test_cache_does_not_expose_or_replace_other_json(self):
        import frame_counts
        store = self.app / "stats.json"
        rows = list(media.visible_rows(self.app, self.library))
        stamp = media.fingerprint(rows)
        for saved in [{"not_a_cache": 1}, {"v": 1, "stamp": stamp,
                       "counts": {"photos": {"n": 2, "extra": "hidden"}, "videos": {"n": 1}}}]:
            store.write_text(json.dumps(saved))
            with patch.object(frame_counts.subprocess, "run", side_effect=AssertionError("unexpected scan")):
                with self.assertRaises(ValueError):
                    frame_counts.counts(self.app, self.library, store)
            self.assertEqual(json.loads(store.read_text()), saved)

    def test_frame_distribution_counts_zero_many_and_failures(self):
        import frame_counts
        rows = [{"video": n == 2, "path": "file"} for n in range(3)]
        with patch.object(frame_counts.subprocess, "run") as worker:
            worker.return_value.stdout = "1\t6\t1\n0\t0\t0\n2\t-1\t0\n"
            counts = frame_counts.analyze(rows, "scanner")
        self.assertEqual(counts["photos"], dict(n=2, gps=1, detected=1, boxes=6, faces_4=1, faces_0=1))
        self.assertEqual(counts["videos"], dict(n=1, gps=0, failed=1))
