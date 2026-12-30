"""Read authorized gallery passages for the owner's existing Kristal index."""
from __future__ import annotations

import json
import os
from pathlib import Path
import sqlite3
import stat
from contextlib import closing
from functools import lru_cache
from typing import Iterator

from archive import RevisionChanged
import session_readings
from session_readings import digest
from story_media import _publication
from story_sources import digest as text_digest, readonly


_LABELS = {"ocr": "画面文字", "scene": "画面分类", "speech": "语音转写",
           "subtitle": "字幕", "description": "画面描述", "color": "主色"}


def _media(support: Path) -> Path:
    # Match Library.media. An isolated worker must never fall back to the real gallery.
    if "PERSONOS_MEDIA" in os.environ:
        return Path(os.environ["PERSONOS_MEDIA"])
    if "PERSONOS_HOME" in os.environ or support != Path.home() / "Library/Application Support/PersonOS":
        return support / "Media"
    return Path.home() / "Pictures/PersonOS"


def _database(path):
    for suffix in ("-shm", "-journal"):
        try:
            info = path.with_name(path.name + suffix).lstat()
        except FileNotFoundError:
            continue
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid():
            raise PermissionError("Unexpected gallery journal")
    main, wal = session_readings._files(path)
    # A first read-only connection after a checkpoint may create an empty WAL.
    return main, wal if wal and wal[2] else None


@lru_cache(maxsize=1)
def _policy(path, generation):
    # Audit writes share the app database. Only actual changes of gallery access or edits
    # should invalidate prepared passages. Never cache the titles or notes themselves.
    with closing(readonly(path)) as db:
        db.execute("PRAGMA trusted_schema=OFF")
        db.execute("PRAGMA busy_timeout=100")
        db.execute("BEGIN")
        if db.execute("SELECT 1 FROM policy WHERE key='media' AND value='off'").fetchone():
            return ""
        return digest(db.execute("""
            SELECT media_id,hidden,CASE WHEN coalesce(hidden,0)=0 THEN title END,
                   CASE WHEN coalesce(hidden,0)=0 THEN note END
            FROM media_edits ORDER BY media_id
        """).fetchall())


def stamp(support: Path) -> str:
    """Observe source and WAL replacements without opening any image, movie or Vision payload."""
    media = _media(support)
    root = support / "TiMem"
    app = support / "PersonOS.sqlite3"
    try:
        if (not media.is_absolute() or ".." in media.parts
                or any(path.is_symlink() for path in (support, root, media))):
            return ""
        photos = _database(media / "Photos.sqlite3")
        policy = _policy(app, _database(app))
        if not policy:
            return ""
        try:
            vision = _database(root / "vision.sqlite3")
        except FileNotFoundError:
            vision = None
        published = _publication(root / "production/video.json")
        return digest(["gallery-1", str(media), policy, photos, vision, published])
    except (OSError, sqlite3.Error, ValueError, TypeError):
        return ""


def _valid_path(media, path):
    if not isinstance(path, str) or not path or "\0" in path:
        return False
    relative = Path(path)
    if relative.is_absolute() or not relative.parts or ".." in relative.parts:
        return False
    # Imported metadata remains useful offline. Never follow a symlink to another library.
    try:
        file = media
        for component in relative.parts:
            file = file / component
            if file.is_symlink():
                return False
        return True
    except OSError:
        return False


def _text(value):
    return isinstance(value, str) and bool(value.strip()) and "\0" not in value


@lru_cache(maxsize=1)
def _scene_names() -> dict[str, str]:
    """Simplified Chinese names for identifiers returned by VNClassifyImageRequest."""
    return json.loads(Path(__file__).with_name("vision-zh-Hans.json").read_bytes())


def _search_text(part: dict) -> str:
    """Use local names as search terms while keeping the original labels for verification."""
    text = part["text"]
    if part["label"] != _LABELS["scene"]:
        return text
    names = _scene_names()
    translated = dict.fromkeys(names[key] for key in text.lower().split() if key in names)
    return " ".join([text, *translated])


def _parts(asset, token):
    for field, label in (("title", "标题"), ("note", "备注")):
        if _text(asset[field]):
            yield dict(label=label, text=asset[field])
    if not asset["data"]:
        return
    try:
        frame = json.loads(asset["data"])
    except (ValueError, TypeError, RecursionError):
        return
    if not isinstance(frame, dict) or frame.get("id") != asset["id"] or frame.get("withheld"):
        return
    passages = frame.get("passages")
    if not isinstance(passages, list):
        passages = []
    # Legacy fields may duplicate hidden passages. Keep unrelated metadata searchable.
    withheld = [p["text"] for p in passages if isinstance(p, dict) and p.get("withheld") and _text(p.get("text"))]
    legacy = [dict(kind="ocr", text=frame.get("text"), seconds=frame.get("frame"))]
    if asset["kind"] == "photo":
        legacy.extend([dict(kind="ocr", text=frame.get("ocr")),
                       dict(kind="description", text=frame.get("description"))])
    labels = frame.get("labels")
    if isinstance(labels, list) and all(isinstance(x, str) for x in labels):
        legacy.append(dict(kind="scene", text=" ".join(labels), seconds=frame.get("frame")))
    passages.extend(p for p in legacy if _text(p["text"]) and not any(t in p["text"] for t in withheld))
    seen = set()
    for passage in passages:
        if not isinstance(passage, dict) or passage.get("withheld"):
            continue
        kind, text = passage.get("kind"), passage.get("text")
        if not isinstance(kind, str) or kind not in _LABELS or not _text(text):
            continue
        if asset["kind"] != "video" and kind in ("speech", "subtitle"):
            continue
        part = dict(label=_LABELS[kind], text=text)
        if "publication" in passage or (asset["kind"] == "video" and kind in ("speech", "description")):
            if not token or passage.get("publication") != token or asset["kind"] != "video":
                continue
            part["publication"] = token
        seconds, duration = passage.get("seconds"), asset["duration_ms"]
        if (asset["kind"] == "video" and type(seconds) in (int, float)
                and type(duration) in (float, int) and 0 <= seconds < min(1_000_000_000, duration / 1000)):
            part["seconds"] = float(seconds)
        identity = (kind, text, part.get("seconds"))
        if identity not in seen:
            seen.add(identity)
            yield part


def _read(support):
    media = _media(support)
    root = support / "TiMem"
    token = _publication(root / "production/video.json")
    with closing(readonly(media / "Photos.sqlite3")) as db:
        db.row_factory = sqlite3.Row
        db.execute("PRAGMA trusted_schema=OFF")
        db.execute("PRAGMA busy_timeout=100")
        db.execute("ATTACH DATABASE ? AS app", ((support / "PersonOS.sqlite3").as_uri() + "?mode=ro",))
        cache = root / "vision.sqlite3"
        frame, join = "NULL", ""
        if cache.is_file():
            db.execute("ATTACH DATABASE ? AS vision", (cache.as_uri() + "?mode=ro",))
            frame = "f.data"
            join = "LEFT JOIN vision.frames f ON f.id=t.id AND f.sha=t.sha256"
        db.execute("BEGIN")
        if db.execute("SELECT 1 FROM app.policy WHERE key='media' AND value='off'").fetchone():
            return
        fields = {r[1] for r in db.execute("PRAGMA main.table_info(timeline_media)")}
        duration = "t.duration_ms" if "duration_ms" in fields else "NULL"
        for asset in db.execute(f"""
            SELECT t.id, t.kind, t.path, t.sha256 AS sha, e.title, e.note,
                   {duration} AS duration_ms, {frame} AS data
            FROM main.timeline_media t LEFT JOIN app.media_edits e ON t.id=e.media_id
            {join}
            WHERE coalesce(e.hidden,0)=0 AND t.kind IN ('photo','video') AND length(t.sha256)>0
        """):
            key, sha = asset["id"], asset["sha"]
            if not _text(key) or not _text(sha) or not _valid_path(media, asset["path"]):
                continue
            parts = list(_parts(asset, token))
            if not parts:
                continue
            title = asset["title"] if _text(asset["title"]) else Path(asset["path"]).name
            kind = asset["kind"]
            version = int(digest([sha, kind, asset["path"], title, parts])[:13], 16) + 1
            yield dict(item="gm-" + text_digest(key), version=version, channel="gallery", kind=kind,
                       title=title, chunks=[_search_text(part) for part in parts],
                       locator=dict(id=key, sha=sha), parts=parts)


def rows(support: Path) -> Iterator[dict]:
    """Finish the database snapshot before handing passages to a potentially slow embedding job."""
    before = stamp(support)
    if not before:
        return
    try:
        selected = list(_read(support))
    except (OSError, sqlite3.Error, ValueError, TypeError):
        selected = []
    if stamp(support) != before:
        raise RevisionChanged("Gallery changed during enumeration")
    yield from selected
    if stamp(support) != before:
        raise RevisionChanged("Gallery changed during preparation")
