"""Incremental on-device Vision pass over the same media visible in the app."""

from __future__ import annotations

import json
import sqlite3
import subprocess
import tempfile
from contextlib import closing
from datetime import datetime

from story_sources import readonly


def visible(support, media):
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
        for key, kind, path, clock, offset, how, sha in db.execute(
            "SELECT id,kind,path,local_time,utc_offset,time_source,sha256 FROM timeline_media ORDER BY local_time"
        ):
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


def scan(root, rows, program):
    selected = {it["id"]: it for it in rows}
    with closing(sqlite3.connect(root / "vision.sqlite3")) as db:
        db.execute("CREATE TABLE IF NOT EXISTS frames(id TEXT PRIMARY KEY,sha TEXT,data TEXT)")
        old = dict(db.execute("SELECT id,sha FROM frames"))
        db.executemany("DELETE FROM frames WHERE id=?", [(key,) for key in old.keys() - selected.keys()])
        db.commit()
        needed = {key for key, row in selected.items() if key not in old or row["sha"] != old[key]}
        if not needed:
            return
        with tempfile.TemporaryFile(mode="w+b", dir=root) as stream:
            for row in selected.values():
                if row["id"] in needed:
                    stream.write((json.dumps(row) + "\n").encode())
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


def evidence(root, rows, counts):
    """Attach the local asset, Vision evidence and frame locator to each source."""
    with closing(readonly(root / "vision.sqlite3")) as db:
        for row in rows:
            raw = db.execute(
                "SELECT data FROM frames WHERE id=? AND sha=?", (row["id"], row["sha"])
            ).fetchone()
            result = json.loads(raw[0])
            kind = "video" if row["video"] else "image"
            counts[kind] += 1
            counts["readable"] += int(result["readable"])
            counts["ocr"] += int(bool(result["text"].strip()))
            counts["classified"] += int(bool(result["labels"]))
            counts["fileClock"] += int(row["clock"] == "file_created")
            title = row["title"] or ""
            body = "\n".join(x.strip() for x in [title, row["note"], result["text"]] if x and x.strip())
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
            details = dict(labels=result["labels"], readable=result["readable"])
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
