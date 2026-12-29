"""Read aggregate metadata for the current PersonOS-visible local media library."""

from __future__ import annotations

from collections import Counter
from contextlib import closing, nullcontext
from datetime import datetime
import hashlib
import json
import math
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Mac/Kristal"))
import story_media
from story_sources import readonly

# Match the earlier neutral subset of VNClassifyImageRequest. Never emit open text.
_LABELS = frozenset("""
    people outdoor sky document screenshot plant food crowd road building
    computer cat vehicle restaurant book vegetable tree car sport mountain
""".split())
_CAPTURE = {"exif_local", "exif_with_offset", "quicktime_local", "quicktime_with_offset"}
_CLOCKS = _CAPTURE | {"file_created", "file_modified"}
_FRAME = """
    SELECT json_extract(data,'$.frame'), json_extract(data,'$.readable'),
           json_extract(data,'$.labels'),
           coalesce(length(trim(json_extract(data,'$.text'), char(9,10,11,12,13,32))), 0)
    FROM frames WHERE id=? AND sha=?
"""


def _digest(value) -> str:
    return hashlib.sha256(json.dumps(value, separators=(",", ":"), allow_nan=False).encode()).hexdigest()


def fingerprint(rows) -> str:
    """Bind a separate scan to the full visible set, versions and selected frames."""
    keys = ("id", "sha", "path", "video", "at", "clock", "frame", "revision")
    return _digest(["media-scope-1", sorted(_digest([r[key] for key in keys]) for r in rows)])


def _revision(path):
    info = path.stat()
    return info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns


def _guard(support, media):
    app = support / "PersonOS.sqlite3"
    store = media / "Photos.sqlite3"
    cache = support / "TiMem/vision.sqlite3"
    originals = media / "Originals"
    if any(path.resolve() != path for path in (app, store, cache, originals)):
        raise PermissionError("Unexpected media source")
    if not app.is_file():
        raise PermissionError("Media permissions unavailable")
    with closing(readonly(app)) as db:
        db.execute("BEGIN")
        policy = db.execute("SELECT value FROM policy WHERE key='media'").fetchall()
        if ("off",) in policy:
            raise PermissionError("Media source paused")
        hidden = db.execute("SELECT media_id FROM media_edits WHERE hidden ORDER BY media_id").fetchall()
    if not store.is_file() or not originals.is_dir():
        raise PermissionError("Media source unavailable")
    versions = []
    for path in (store, cache):
        for file in (path, path.with_name(path.name + "-wal")):
            if file.is_symlink():
                raise PermissionError("Unexpected media store")
            versions.append(_revision(file) if file.is_file() else None)
    return _digest([policy, hidden, versions])


def _scan(support, media):
    before = _guard(support, media)
    originals = media / "Originals"
    cache = support / "TiMem/vision.sqlite3"
    rows, seen = [], set()
    with closing(readonly(cache)) if cache.is_file() else nullcontext() as db:
        if db is not None:
            db.execute("BEGIN")
        for item in story_media.visible(support, media):
            file = Path(item["path"])
            if not file.is_relative_to(originals) or not file.is_file():
                raise PermissionError("Unverified media location")
            if not item["id"] or item["id"] in seen or not item["sha"]:
                raise PermissionError("Unverified media record")
            seen.add(item["id"])
            row = {k: item[k] for k in ("id", "sha", "path", "video", "at", "clock")}
            raw = db.execute(_FRAME, (item["id"], item["sha"])).fetchone() if db else None
            frame, readable, labels, chars = raw or (None, False, None, 0)
            if frame is not None and (not math.isfinite(frame) or frame < 0):
                raise ValueError("Invalid frame time")
            tags = json.loads(labels) if labels else []
            if not isinstance(tags, list):
                raise ValueError("Invalid frame labels")
            row.update(frame=frame, revision=_revision(file), cached=bool(raw),
                       readable=bool(readable), classified=bool(tags), chars=chars,
                       labels=sorted(_LABELS.intersection(tags)))
            rows.append(row)
    if _guard(support, media) != before:
        raise PermissionError("Media access or source changed")
    stamp = _digest([before, fingerprint(rows),
                     [(r["cached"], r["readable"], r["classified"], r["chars"], r["labels"])
                      for r in rows]])
    return stamp, rows


def visible_rows(support: Path, media: Path):
    """For local scanning only. Consume fully, then compare fingerprints before release."""
    stamp, rows = _scan(support, media)
    keys = ("id", "sha", "path", "video", "at", "clock", "frame", "revision")
    for row in rows:
        yield {key: row[key] for key in keys}
    if stamp != _scan(support, media)[0]:
        raise PermissionError("Media access or source changed")


def _summarize(rows):
    clocks, daily, hours, labels = Counter(), Counter(), Counter(), Counter()
    for row in rows:
        clock = row["clock"]
        clocks[clock if clock in _CLOCKS else "other"] += 1
        if clock in _CAPTURE:
            at = datetime.fromisoformat(row["at"])
            daily[at.date().isoformat()] += 1
            hours[at.hour] += 1
        labels.update(row["labels"])
    return dict(n=len(rows), distinct_bytes=len({r["sha"] for r in rows}),
                dated_n=sum(daily.values()), dated_days=len(daily),
                dated_hours=[hours[h] for h in range(24)], daily=dict(sorted(daily.items())),
                clocks=dict(sorted(clocks.items())), vision_n=sum(r["cached"] for r in rows),
                readable=sum(r["readable"] for r in rows), classified=sum(r["classified"] for r in rows),
                labels=dict(sorted(labels.items(), key=lambda x: (-x[1], x[0]))),
                ocr=sum(r["chars"] > 0 for r in rows), ocr_chars=sum(r["chars"] for r in rows),
                gps=None)


def read(support: Path, media: Path, *, stamp_only=False):
    """Return an in-memory revision and aggregates. Recheck the revision before publishing."""
    stamp, rows = _scan(support, media)
    if stamp_only:
        return stamp, {}
    data = {key: _summarize([r for r in rows if r["video"] == flag])
            for key, flag in (("photos", False), ("videos", True))}
    if stamp != _scan(support, media)[0]:
        raise PermissionError("Media access or source changed")
    return stamp, data
