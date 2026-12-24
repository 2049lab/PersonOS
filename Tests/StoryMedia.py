"""Self-contained native integration test. All identifiers and evidence are fictional."""

import collections
import json
import os
import sqlite3
import sys
import tempfile
from contextlib import closing
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))
from stories import project
from story_index import read
from story_media import evidence, scan, visible
from story_sources import signature


def check(root):
    camera = root / "photos"
    camera.mkdir()
    with closing(sqlite3.connect(root / "PersonOS.sqlite3")) as app:
        app.executescript("""
            CREATE TABLE policy(key TEXT PRIMARY KEY, value TEXT);
            CREATE TABLE media_edits(media_id TEXT PRIMARY KEY, title TEXT, note TEXT, hidden INTEGER);
            INSERT INTO media_edits VALUES('hidden','','',1);
        """)
    with closing(sqlite3.connect(camera / "Photos.sqlite3")) as photo:
        photo.executescript("""
            CREATE TABLE timeline_media(id TEXT,kind TEXT,path TEXT,local_time TEXT,utc_offset TEXT,time_source TEXT,sha256 TEXT);
            INSERT INTO timeline_media VALUES
              ('image','photo','image.jpg','2025-01-02T10:00:00','+08:00','exif_with_offset','a'),
              ('movie','video','movie.mp4','2025-01-02T10:01:00','+08:00','quicktime_with_offset','b'),
              ('other','photo','other.jpg','2025-01-02T10:02:00','+08:00','file_created','c'),
              ('hidden','photo','hidden.jpg','2025-01-02T10:03:00','+08:00','exif_local','d');
        """)
    # Supply cached OCR. The scanner must not start another process on a cache hit.
    with closing(sqlite3.connect(root / "vision.sqlite3")) as vision:
        vision.execute("CREATE TABLE frames(id TEXT PRIMARY KEY,sha TEXT,data TEXT)")
        for i, key in enumerate(["image", "movie", "other", "hidden"]):
            result = dict(
                id=key,
                readable=True,
                frame=2.125 if key == "movie" else None,
                text="Cedar Trail Z17" if i != 2 else "",
                labels=["tree"],
            )
            vision.execute("INSERT INTO frames VALUES(?,?,?)", (key, "abcd"[i], json.dumps(result)))
        vision.commit()

    def stamp():
        return signature(root, root / "archive", camera)

    path = root / "index.sqlite3"

    def rebuild():
        candidates = list(visible(root, camera))
        scan(root, candidates, root / "must-not-run")
        counts = collections.Counter()
        rows = list(evidence(root, candidates, counts))
        project(root, rows, counts, stamp())
        return counts

    stats = rebuild()
    assert stats["total"] == 3 and stats["native"] == 2 and stats["mixed"] == 1
    (story,) = read(path, stamp(), dict(action="list", mode=0))["items"]
    photo, video = read(path, stamp(), dict(action="detail", id=story["id"]))["steps"]
    assert photo["original"] == "media-image" and video["original"] == "media-movie"
    assert video["at"] - photo["at"] >= 62 and "2.12" in video["note"]
    assert len(read(path, stamp(), dict(action="list", mode=2, query="tree"))["items"]) == 3
    with closing(sqlite3.connect(root / "PersonOS.sqlite3")) as app:
        app.execute("INSERT INTO media_edits VALUES('image','','',1)")
        app.commit()
    assert read(path, stamp(), dict(action="list")) is None
    stats = rebuild()
    assert stats["total"] == 2 and stats["mixed"] == 0
    with closing(sqlite3.connect(root / "vision.sqlite3")) as cache:
        assert set(cache.execute("SELECT id FROM frames")) == {("movie",), ("other",)}
    with closing(sqlite3.connect(root / "PersonOS.sqlite3")) as app:
        app.execute("INSERT INTO policy VALUES('media','off')")
        app.commit()
    assert read(path, stamp(), dict(action="list")) is None and rebuild()["total"] == 0


if __name__ == "__main__":
    os.umask(0o077)
    with tempfile.TemporaryDirectory() as tmp:
        check(Path(tmp))
    print("TiMem OK: local OCR reuse, cross-media evidence, hidden assets and source removal")
