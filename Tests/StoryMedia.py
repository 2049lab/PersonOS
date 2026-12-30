"""Self-contained native integration test. All identifiers and evidence are fictional."""

import collections
import json
import os
import sqlite3
import sys
import tempfile
from contextlib import closing
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))
from decision_reviews import review
from stories import MODEL_DIR, open_store, project
from story_index import read
from story_media import evidence, refresh_publication, scan, visible
from story_sources import inputs, signature


def check_paused_inputs(root, index, stamp):
    # The policy stamp must still include archive sources when media is off.
    original = stamp()
    with closing(sqlite3.connect(index)) as db:
        db.execute("UPDATE state SET stats=?", (json.dumps({"formal": 1}),))
        db.commit()
    assert review(root, index, original, dict(action="reviews"))["status"] == "ready"

    def item(identifier, channel):
        return dict(
            item_id=identifier, external_id=identifier, version=1, occurred_at="2025-01-02",
            metadata=dict(id=identifier, channel=channel), payload=dict(content=[dict(text="Cedar")]),
            kind="document", subtype="note",
        )

    rows = [item("n1", "manual"), item("n2", "manual"), item("clip", "browser")]
    with closing(sqlite3.connect(root / "PersonOS.sqlite3")) as app:
        app.execute("INSERT INTO policy VALUES('chat','off')")
        app.commit()
        assert stamp() == original
        for key, expected in (("browser", ["n1", "n2"]), ("local-journal:n1", ["n2", "clip"])):
            app.execute("INSERT INTO policy VALUES(?,'off')", (key,))
            app.commit()
            current = stamp()
            assert read(index, current, dict(action="list")) is None
            for action in ("reviews", "related"):
                assert review(root, index, current, dict(action=action)) == {"status": "changed"}
            with patch("story_sources.original_items", return_value=rows):
                result = inputs(root, root / "archive", collections.Counter())
                assert [row["origin"]["original"] for row in result] == expected
            app.execute("UPDATE policy SET value='on' WHERE key=?", (key,))
            app.commit()
            assert stamp() == original


def check_passages(root, camera):
    """An approved track can be replaced or withdrawn independently of the local OCR."""
    production = root / "production"
    production.mkdir()
    publication = production / "video.json"
    track = dict(id="movie", sha="b", duration=15,
                 frames=[dict(time=6.25, text="后段字幕", labels=["lake"])],
                 speech=[dict(start=8, end=10, text="途经雪山")],
                 windows=[dict(start=0, end=15, description="一艘小船")])

    def read_video():
        with closing(sqlite3.connect(root / "vision.sqlite3")) as cache:
            return json.loads(cache.execute("SELECT data FROM frames WHERE id='movie'").fetchone()[0])

    def refresh():
        refresh_publication(root, visible(root, camera, videos_only=True))
        video = read_video()
        assert video["text"] == "Cedar Trail Z17" and video["frame"] == 2.125
        assert {"kind": "ocr", "text": "Cedar Trail Z17", "seconds": 2.125} in video["passages"]
        return [p for p in video.get("passages", []) if "publication" in p]

    publication.write_text(json.dumps({"movie": track}))
    scan(root, list(visible(root, camera)), root / "must-not-run")
    assert read_video()["passages"]
    passages = refresh()
    assert {(p["kind"], p["seconds"], p["text"]) for p in passages} == {
        ("ocr", 6.25, "后段字幕"), ("scene", 6.25, "lake"),
        ("speech", 8, "途经雪山"), ("description", 0, "一艘小船"),
    }
    s = publication.stat()
    assert {p["publication"] for p in passages} == {
        f"{s.st_ino}:{s.st_size}:{s.st_mtime_ns // 10**9}:{s.st_mtime_ns % 10**9}"
    }
    publication.write_text(json.dumps({"movie": dict(track, sha="different")}))
    assert refresh() == []
    publication.write_text(json.dumps({"movie": dict(track, id="wrong")}))
    assert refresh() == []
    publication.write_text(json.dumps({"movie": dict(track, frames=[], windows=[],
                                                    speech=[dict(start=20, end=21, text="outside")])}))
    assert refresh() == []
    publication.write_text(json.dumps({"movie": track}))
    assert refresh()
    publication.write_text("{")
    assert refresh() == []
    publication.write_text(json.dumps({"movie": track}))
    assert refresh()
    publication.rename(production / "elsewhere")
    publication.symlink_to("elsewhere")
    assert refresh() == []
    publication.unlink()
    assert refresh() == []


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

    with open_store(root / MODEL_DIR) as k:
        import kristal
        assert kristal.__version__ == "0.2.3"
        models = k.runtime.pipeline.models
        for name in ("timem", "timem_stories"):
            assert models.get(name).sources == ("*/*",)
            assert not models.get(name).uses_lens
        assert models.get("life_timeline").uses_lens and models.get("social_graph").uses_lens
    stats = rebuild()
    assert stats["total"] == 3 and stats["native"] == 2 and stats["mixed"] == 1
    (story,) = read(path, stamp(), dict(action="list", mode=0))["items"]
    photo, video = read(path, stamp(), dict(action="detail", id=story["id"]))["steps"]
    assert photo["original"] == "media-image" and video["original"] == "media-movie"
    assert video["at"] - photo["at"] >= 62 and "2.12" in video["note"]
    assert len(read(path, stamp(), dict(action="list", mode=2, query="tree"))["items"]) == 3
    check_passages(root, camera)
    with closing(sqlite3.connect(root / "PersonOS.sqlite3")) as app:
        app.execute("INSERT INTO media_edits VALUES('image','','',1)")
        app.commit()
    assert read(path, stamp(), dict(action="list")) is None
    stats = rebuild()
    assert stats["total"] == 2 and stats["mixed"] == 0
    with closing(sqlite3.connect(root / "vision.sqlite3")) as cache:
        assert set(cache.execute("SELECT id FROM frames")) == {("movie",), ("other",)}
    # A helper failure during replacement must not preserve the previous byte version.
    changed = [dict(it, sha="replacement") if it["id"] == "movie" else it for it in visible(root, camera)]
    try:
        scan(root, changed, root / "missing-helper")
        raise AssertionError("Expected a new scan for the changed SHA")
    except FileNotFoundError:
        pass
    with closing(sqlite3.connect(root / "vision.sqlite3")) as cache:
        assert set(cache.execute("SELECT id FROM frames")) == {("other",)}
    with closing(sqlite3.connect(root / "PersonOS.sqlite3")) as app:
        app.execute("INSERT INTO policy VALUES('media','off')")
        app.commit()
    assert read(path, stamp(), dict(action="list")) is None and rebuild()["total"] == 0
    check_paused_inputs(root, path, stamp)


if __name__ == "__main__":
    os.umask(0o077)
    with tempfile.TemporaryDirectory() as tmp:
        check(Path(tmp))
    print("TiMem OK: local OCR reuse, cross-media evidence, hidden assets and source removal")
