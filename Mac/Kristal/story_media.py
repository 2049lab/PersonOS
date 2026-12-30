"""Incremental on-device Vision pass over the same media visible in the app."""

from __future__ import annotations

import json
import math
import os
import sqlite3
import stat
import subprocess
import tempfile
from contextlib import closing
from datetime import datetime

from story_sources import readonly


def visible(support, media, *, videos_only=False):
    database = media / "Photos.sqlite3"
    if not database.is_file() or not (support / "PersonOS.sqlite3").is_file():
        return
    with closing(readonly(support / "PersonOS.sqlite3")) as app:
        if app.execute("SELECT 1 FROM policy WHERE key='media' AND value='off'").fetchone():
            return
        edits = {
            k: (title, note, hidden)
            for k, title, note, hidden in app.execute("SELECT media_id,title,note,hidden FROM media_edits")
        }
    with closing(readonly(database)) as db:
        query = "SELECT id,kind,path,local_time,utc_offset,time_source,sha256 FROM timeline_media"
        if videos_only:
            query += " WHERE kind='video'"
        for key, kind, path, clock, offset, how, sha in db.execute(query + " ORDER BY local_time"):
            title, note, hidden = edits.get(key, ("", "", 0))
            if hidden:
                continue
            file = (media / path).resolve()
            if not file.is_relative_to(media.resolve()):
                raise ValueError("Media outside import")
            date = datetime.fromisoformat(clock + (offset or "")).astimezone()
            yield dict(
                id=key,
                path=str(file),
                video=kind == "video",
                at=date.isoformat(),
                clock=how,
                sha=sha,
                title=title,
                note=note,
            )


def _publication(path):
    """Shared with the gallery reader. Changes and withdrawals invalidate each derived passage."""
    try:
        if path.parent.is_symlink():
            return None
        info = path.lstat()
        if stat.S_ISREG(info.st_mode):
            seconds, nanos = divmod(info.st_mtime_ns, 10**9)
            return f"{info.st_ino}:{info.st_size}:{seconds}:{nanos}"
    except OSError:
        pass
    return None


def _published_passages(track, row, token):
    if not isinstance(track, dict) or track.get("id") != row["id"] or track.get("sha") != row["sha"]:
        return
    duration = track.get("duration")
    if type(duration) not in (int, float) or not 0 < duration < math.inf:
        return
    for field, kind in (("speech", "speech"), ("windows", "description"), ("frames", "ocr")):
        entries = track.get(field)
        if not isinstance(entries, list):
            continue
        for entry in entries:
            if not isinstance(entry, dict):
                continue
            seconds = entry.get("time" if field == "frames" else "start")
            if type(seconds) not in (int, float) or not 0 <= seconds <= duration + 0.05:
                continue
            if field != "frames":
                end = entry.get("end")
                if type(end) not in (int, float) or not seconds < end <= duration + 0.05:
                    continue
            text = entry.get("description" if field == "windows" else "text")
            if isinstance(text, str) and text.strip():
                point = dict(text=text.strip(), kind=kind, seconds=seconds, publication=token)
                if field != "frames":
                    point["end"] = end
                yield point
            labels = entry.get("labels")
            if field == "frames" and isinstance(labels, list):
                scene = " ".join(label for label in labels if isinstance(label, str)).strip()
                if scene:
                    yield dict(text=scene, kind="scene", seconds=seconds, publication=token)


def refresh_publication(root, rows):
    """Reconcile approved video evidence without reprocessing existing assets or rebuilding stories."""
    cache = root / "vision.sqlite3"
    if cache.is_symlink() or not cache.is_file():
        return
    path = root / "production" / "video.json"
    token = _publication(path)
    videos = {r["id"]: r for r in rows if r["video"] and r["sha"]}
    if not videos:
        return
    with closing(sqlite3.connect(cache)) as db:
        stale = []
        keys = list(videos)
        for offset in range(0, len(keys), 400):
            batch = keys[offset:offset + 400]
            params = ",".join("?" for _ in batch)
            for key, sha, data in db.execute(
                f"SELECT id,sha,data FROM frames WHERE id IN ({params}) AND json_extract(data,'$.publication') IS NOT ?",
                (*batch, token),
            ):
                if sha == videos[key]["sha"]:
                    stale.append((key, sha, data))
        if not stale:
            return
        tracks = {}
        if token:
            try:
                with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as stream:
                    contents = json.load(stream)
                    if isinstance(contents, dict):
                        tracks = contents
            except (OSError, ValueError):
                token = None
        with db:
            for key, sha, data in stale:
                result = json.loads(data)
                passages = [p for p in result.get("passages", []) if "publication" not in p]
                # The gallery's fallback for a legacy one-frame asset is replaced by this array.
                if not passages and result.get("text"):
                    passages.append(dict(kind="ocr", text=result["text"], seconds=result.get("frame")))
                seen = {(p["kind"], p["text"], p.get("seconds"), p.get("end")) for p in passages}
                for entry in _published_passages(tracks.get(key), videos[key], token):
                    identity = (entry["kind"], entry["text"], entry["seconds"], entry.get("end"))
                    if identity not in seen:
                        seen.add(identity)
                        passages.append(entry)
                result.update(passages=passages, publication=token)
                raw = json.dumps(result, ensure_ascii=False, separators=(",", ":"))
                db.execute("UPDATE frames SET data=? WHERE id=? AND sha=? AND data=?", (raw, key, sha, data))
            if token and _publication(path) != token:
                db.rollback()


def scan(root, rows, program):
    selected = {it["id"]: it for it in rows}
    cache = root / "vision.sqlite3"
    if cache.is_symlink():
        raise ValueError("Unexpected Vision cache location")
    with closing(sqlite3.connect(cache)) as db:
        db.execute("CREATE TABLE IF NOT EXISTS frames(id TEXT PRIMARY KEY,sha TEXT,data TEXT)")
        old = dict(db.execute("SELECT id,sha FROM frames"))
        needed = {key for key, row in selected.items() if key not in old or row["sha"] != old[key]}
        removed = (old.keys() - selected.keys()) | (old.keys() & needed)
        db.executemany("DELETE FROM frames WHERE id=?", [(key,) for key in removed])
        db.commit()
        if needed:
            _recognize(root, db, program, selected, needed)
    refresh_publication(root, selected.values())


def _recognize(root, db, program, selected, needed):
    with tempfile.TemporaryFile(mode="w+b", dir=root) as stream:
        for row in selected.values():
            if row["id"] in needed:
                request = {field: row[field] for field in ("id", "path", "video")}
                stream.write((json.dumps(request) + "\n").encode())
        stream.seek(0)
        with subprocess.Popen(
            [str(program)], stdin=stream, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL
        ) as job:
            for line in job.stdout:
                value = json.loads(line)
                key = value["id"]
                needed.remove(key)
                db.execute(
                    "INSERT OR REPLACE INTO frames VALUES(?,?,?)",
                    (key, selected[key]["sha"], line.decode()),
                )
                if len(needed) % 25 == 0:
                    db.commit()
            if job.wait() or needed:
                raise ValueError("Incomplete media pass")
            db.commit()


def photo_passages(result):
    """Only source text on this photo. Never promote scene labels or a withdrawn video track."""
    fields = [("ocr", result.get("text")), ("ocr", result.get("ocr")),
              ("description", result.get("description"))]
    entries = result.get("passages")
    if isinstance(entries, list):
        fields.extend((p.get("kind"), p.get("text")) for p in entries
                      if isinstance(p, dict) and not p.get("withheld") and "publication" not in p)
    seen = set()
    for kind, text in fields:
        if kind not in ("ocr", "description") or not isinstance(text, str) or not text.strip():
            continue
        text = text.strip()
        if (kind, text) not in seen:
            seen.add((kind, text))
            yield dict(kind=kind, text=text)


def evidence(root, rows, counts):
    """Attach the local asset, Vision evidence and frame locator to each source."""
    with closing(readonly(root / "vision.sqlite3")) as db:
        for row in rows:
            raw = db.execute(
                "SELECT data FROM frames WHERE id=? AND sha=?", (row["id"], row["sha"])
            ).fetchone()
            try:
                result = json.loads(raw[0]) if raw and row["sha"] else None
            except ValueError:
                result = None
            if (not isinstance(result, dict) or result.get("id") != row["id"]
                    or result.get("withheld")):
                result = {}
            kind = "video" if row["video"] else "image"
            counts[kind] += 1
            readable = result.get("readable") is True
            labels = result.get("labels")
            labels = [x for x in labels if isinstance(x, str)] if isinstance(labels, list) else []
            counts["readable"] += int(readable)
            counts["classified"] += int(bool(labels))
            counts["fileClock"] += int(row["clock"] == "file_created")
            title = row["title"] or ""
            if row["video"]:
                # Published tracks have their own clock and withdrawal checks. Do not
                # attach an entire track to the representative frame.
                text = result.get("text")
                snippets = [text.strip()] if isinstance(text, str) and text.strip() else []
                counts["ocr"] += int(bool(snippets))
            else:
                passages = list(photo_passages(result))
                kinds = {p["kind"] for p in passages}
                counts["ocr"] += int("ocr" in kinds)
                counts["imageDescription"] += int("description" in kinds)
                counts["imageMissingText"] += int(not passages)
                snippets = list(dict.fromkeys(p["text"] for p in passages))
            body = "\n".join(x.strip() for x in [title, row["note"], *snippets] if x and x.strip())
            # A generic scene tag alone is weak evidence. Keep it searchable in
            # the archive, but don't merge unrelated assets on the basis of it.
            stamp = row["at"]
            frame = result.get("frame") if row["video"] else None
            origin = dict(
                library=kind,
                item=row["id"],
                version=row["sha"],
                subtype=kind,
                title=title,
                original="media-" + row["id"],
                frame=frame,
                clock=row["clock"],
            )
            details = dict(labels=labels, readable=readable)
            if not row["video"]:
                details["passages"] = passages
            yield dict(
                external="media-" + row["id"],
                at=stamp,
                sub=kind,
                origin=origin,
                text=body,
                turns=[],
                path=row["path"],
                details=details,
            )
