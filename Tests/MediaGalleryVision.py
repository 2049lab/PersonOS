"""Run the shipping gallery scanner against the synthetic fixtures from media-evidence.sh."""

import collections
import hashlib
import json
import sqlite3
import sys
from contextlib import closing
from pathlib import Path
from tempfile import TemporaryDirectory

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))
from story_media import evidence, scan, visible


def check(root, helper, picture, replacement):
    media = root / "Media"
    media.mkdir()
    shot = media / "still.png"
    with closing(sqlite3.connect(root / "PersonOS.sqlite3")) as app, closing(
        sqlite3.connect(media / "Photos.sqlite3")
    ) as gallery:
        app.executescript("""
            CREATE TABLE policy(key TEXT PRIMARY KEY, value TEXT);
            CREATE TABLE media_edits(media_id TEXT PRIMARY KEY, title TEXT, note TEXT, hidden INTEGER);
        """)
        gallery.execute("""
            CREATE TABLE timeline_media(id TEXT PRIMARY KEY,kind TEXT,path TEXT,local_time TEXT,
                                        utc_offset TEXT,time_source TEXT,sha256 TEXT)
        """)

        def replace(path):
            data = path.read_bytes()
            shot.write_bytes(data)
            gallery.execute("""
                INSERT OR REPLACE INTO timeline_media VALUES
                ('still','photo','still.png','2025-03-10T15:04:00','+08:00','exif_with_offset',?)
            """, [hashlib.sha256(data).hexdigest()])
            gallery.commit()

        def index(program):
            rows = list(visible(root, media))
            scan(root, rows, program)
            with closing(sqlite3.connect(root / "vision.sqlite3")) as cache:
                saved = list(cache.execute("SELECT id,sha,data FROM frames"))
            if not rows:
                assert not saved
                return None
            assert len(rows) == len(saved) == 1
            assert saved[0][:2] == ("still", rows[0]["sha"])
            counts = collections.Counter()
            source, = evidence(root, rows, counts)
            assert source["origin"]["original"] == "media-still"
            assert source["path"] == str(shot)
            return source, counts, json.loads(saved[0][2])

        replace(picture)
        original = index(helper)
        source, counts, result = original
        assert "NORTHBRIDGE" in source["text"] and counts["ocr"] == 1
        ocr = next(p for p in result["passages"] if p["kind"] == "ocr")
        assert ocr["lines"][0]["box"][1] > 0.6
        assert index(root / "must-not-start") == original
        replace(replacement)
        source, counts, result = index(helper)
        assert not source["text"] and counts["imageMissingText"] == 1
        assert "NORTHBRIDGE" not in str(result)
        assert any(p["kind"] == "color" and "blue" in p["text"] for p in result["passages"])
        app.execute("INSERT INTO media_edits VALUES('still','','',1)")
        app.commit()
        assert index(root / "must-not-start") is None
        app.execute("DELETE FROM media_edits")
        app.commit()
        index(helper)
        app.execute("INSERT INTO policy VALUES('media','off')")
        app.commit()
        assert index(root / "must-not-start") is None


if __name__ == "__main__":
    with TemporaryDirectory() as temp:
        check(Path(temp), *map(Path, sys.argv[1:]))
    print("PASS  shipping gallery helper, version reuse, replacement, hidden and withdrawn gallery")
