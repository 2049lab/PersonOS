"""Resolve curated readings against the currently visible, disposable Atlas index."""

from __future__ import annotations

from contextlib import closing
import json
from pathlib import Path
import re

from story_sources import digest, readonly

PAGE = 8000
BATCH = 40


def material(support: Path) -> list:
    path = support / "Insights" / "DecisionReviews.json"
    if not path.is_file() or path.is_symlink() or path.parent.is_symlink():
        return []
    if path.stat().st_mode & 0o077 or path.stat().st_size > 4_000_000:
        raise PermissionError("Unexpected review file")
    payload = json.loads(path.read_bytes())
    if payload.get("version") != 1:
        raise ValueError("Unknown review version")
    return payload["topics"]


def bind(topic, originals):
    events = []
    for e in topic["events"]:
        source = originals.get(e["source"])
        if not source or not (0 <= e["start"] and 0 < e["length"] <= 4096):
            return None
        # Appends are safe. An edited speaker, message or reference table invalidates the reading.
        if not e["start"] + e["length"] <= e["bound"] <= len(source["body"]):
            return None
        if digest(source["body"][: e["bound"]]) != e["bodyHash"]:
            return None
        text = source["body"][e["start"] : e["start"] + e["length"]]
        if len(text) != e["length"] or digest(text) != e["hash"]:
            return None
        if events and e["at"] < events[-1]["at"]:
            return None
        events.append(
            dict(
                e,
                quote=text,
                offset=e["start"] // PAGE,
                name=source["name"],
                original=source["original"],
                title=source["title"][:100],
            )
        )
    if not 0 <= topic["pivot"] < len(events) - 1:
        return None
    if not topic["goals"] or not all(
        0 <= g["event"] < len(events) for g in topic["goals"]
    ):
        return None
    return dict(topic, events=events)


def related(db, topic, offset, only_uncited):
    # Search in the same read transaction. A keyword match cannot authorize an original.
    if not topic:
        return [], False
    terms = [re.escape(t.strip()) for t in topic["terms"] if 2 <= len(t.strip()) <= 64]
    if not terms:
        return [], False
    pattern = re.compile("|".join(terms), re.IGNORECASE)
    cited = {event["source"] for event in topic["events"]}
    hits = []
    skip = max(0, int(offset))
    for row in db.execute("select * from originals order by at desc,id"):
        if only_uncited and row["id"] in cited:
            continue
        text = row["body"]
        match = pattern.search(text)
        if not match and not pattern.search(row["title"]):
            continue
        if skip:
            skip -= 1
            continue
        start = match.start() if match else 0
        hits.append(
            dict(
                source=row["id"],
                offset=start // PAGE,
                title=row["title"][:96],
                original=row["original"],
                at=row["at"],
                name=row["name"],
                phase="cited" if row["id"] in cited else "match",
                head=match[0] if match else None,
                note=match[0] if match else "标题",
                body=" ".join(text[max(0, start - 52) : start + 94].split()),
            )
        )
        if len(hits) > BATCH:
            break
    return hits[:BATCH], len(hits) > BATCH


def review(support: Path, index: Path, stamp: str, request: dict) -> dict:
    import sqlite3

    if not index.is_file() or index.is_symlink():
        return dict(status="waiting")
    with closing(readonly(index)) as db:
        db.row_factory = sqlite3.Row
        db.execute("begin")
        saved, stats = db.execute("select stamp,stats from state").fetchone()
        if saved != stamp or json.loads(stats).get("formal") != 1:
            return dict(status="changed")
        topics = material(support)
        if request["action"] == "related":
            topics = [t for t in topics if t["id"] == request.get("id")]
        ids = list({e["source"] for t in topics for e in t["events"]})
        originals = {}
        for i in range(0, len(ids), 200):
            chunk = ids[i : i + 200]
            marks = ",".join("?" for _ in chunk)
            originals.update(
                {
                    r["id"]: r
                    for r in db.execute(
                        f"select id,name,title,body,original from originals where id in ({marks})",
                        chunk,
                    )
                }
            )
        topics = [value for t in topics if (value := bind(t, originals))]
        if request["action"] == "related":
            rows, more = related(
                db,
                topics[0] if topics else None,
                request.get("offset", 0),
                request.get("mode") == 1,
            )
            return dict(status="ready", stamp=stamp, steps=rows, more=more)
        return dict(status="ready", stamp=stamp, reviews=topics)
