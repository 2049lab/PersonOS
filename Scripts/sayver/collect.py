"""Read complete pages before publishing a resource. Never request audio bytes here."""

from __future__ import annotations

import hashlib
import json
import sqlite3
import time
from contextlib import closing
from datetime import date, datetime, timedelta
from pathlib import Path
from urllib.parse import urlsplit

from channels import DEFAULT_DISABLED, connection
from channels import can_collect as enabled
from mcp import RESOURCE, ROOT, Failure, source_zone

# Untagged caches predate zone-aware sync and could only have been collected in this zone.
LEGACY_ZONE = "Asia/Shanghai"
DAY = timedelta(days=1)
START = date(1970, 1, 1)


def archive_zone(db):
    return source_zone(get(db, "timezone", LEGACY_ZONE))


def today(zone):
    return datetime.now(zone).date()


def day(ms, zone):
    return datetime.fromtimestamp(ms / 1000, zone).date()


def encode(value):
    return json.dumps(value, sort_keys=True, ensure_ascii=False, separators=(",", ":"))


def open_store(path: Path):
    db = sqlite3.connect(path, timeout=10)
    db.executescript("""
    CREATE TABLE IF NOT EXISTS cache(
      kind TEXT, key TEXT, body TEXT, observed INTEGER, checked INTEGER,
      PRIMARY KEY(kind,key));
    CREATE TABLE IF NOT EXISTS jobs(name TEXT PRIMARY KEY, value TEXT);
    CREATE TABLE IF NOT EXISTS snapshots(
      kind TEXT, key TEXT, observed INTEGER, body TEXT, PRIMARY KEY(kind,key,observed));
    CREATE TABLE IF NOT EXISTS queue(
      kind TEXT, key TEXT, args TEXT, checked INTEGER DEFAULT 0, state TEXT DEFAULT 'pending',
      PRIMARY KEY(kind,key));
    CREATE INDEX IF NOT EXISTS due ON queue(kind,checked);
    CREATE INDEX IF NOT EXISTS by_start ON cache(kind,json_extract(body,'$.started_at'),key)
       WHERE kind IN ('event','recording');
    CREATE INDEX IF NOT EXISTS awaiting_text ON queue(checked,key)
       WHERE kind='transcript' AND state IN ('pending','processing','unavailable','review_pending');
    """)
    if db.execute("SELECT 1 FROM jobs LIMIT 1").fetchone() is None:
        with db:
            db.execute(
                "INSERT OR IGNORE INTO jobs(name,value) VALUES('disabled',?)", (encode(DEFAULT_DISABLED),)
            )
    return db


def get(db, key, default=None):
    row = db.execute("SELECT value FROM jobs WHERE name=?", (key,)).fetchone()
    return json.loads(row[0]) if row else default


def mark(db, key, value):
    db.execute("INSERT OR REPLACE INTO jobs VALUES(?,?)", (key, encode(value)))


def put(db, kind, key, value, *, versions=False):
    raw = encode(value)
    now = time.time_ns() // 1000000
    previous = db.execute("SELECT body,observed FROM cache WHERE kind=? AND key=?", (kind, key)).fetchone()
    if previous and previous[0] == raw:
        return
    if previous:
        now = max(now, previous[1] + 1)
    if versions:
        db.execute("INSERT INTO snapshots VALUES(?,?,?,?)", (kind, key, now, raw))
    db.execute("INSERT OR REPLACE INTO cache VALUES(?,?,?,?,?)", (kind, key, raw, now, now))
    mark(db, "dirty", True)


def legacy():
    stores = list((ROOT / "Sayver").glob("*/Kristal/kristal.db"))
    if len(stores) > 1:
        raise Failure("ambiguous-account")
    if not stores:
        return None, [], []
    path = stores[0]
    if path.resolve() != path:
        raise Failure("unexpected-archive-path")
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as src:
        rows = src.execute("""SELECT occurred_at, metadata FROM kristal_items
            WHERE visibility IN ('app','domain') AND owner_app_id='personos' AND user_id='local'
            AND json_extract(metadata,'$.record_type') IN ('recording','event') ORDER BY occurred_at""")
        recordings, events = [], []
        for at, raw in rows:
            m = json.loads(raw)
            if m["record_type"] == "event":
                events.append(dict(recording_id=m["recording_id"], event_id=m["event_id"]))
            else:
                recordings.append((at[:10], m["recording_id"]))
    return path.parents[1].name, recordings, events


def read_pages(c, tool, field, **args):
    """Validate each page, including empty intermediate pages, before yielding it."""
    seen = {args["cursor"]} if "cursor" in args else set()
    while True:
        page = c.call(tool, **args)
        if not isinstance(page, dict) or page.get("partial") or page.get("error"):
            raise Failure("incomplete-" + tool)
        if page.get("timezone", c.zone) != c.zone:
            raise Failure("wrong-timezone")
        if page.get("status") == "unavailable":
            if seen:
                raise Failure("page-changed-" + tool)
            return
        if page.get("status") or not isinstance(page.get(field), list) or "next_cursor" not in page:
            raise Failure("incomplete-" + tool)
        if "kind" in args and page.get("kind") != args["kind"]:
            raise Failure("wrong-kind")
        cursor = page["next_cursor"]
        if cursor is not None:
            if not isinstance(cursor, str) or not cursor or cursor in seen or len(seen) >= 10000:
                raise Failure("cursor-loop-" + tool)
            seen.add(cursor)
            args["cursor"] = cursor
        yield page
        if cursor is None:
            return


def pages(c, tool, field="items", *, unavailable=None, **args):
    """A failed page never resembles a complete empty result."""
    rows = []
    missing = None
    for page in read_pages(c, tool, field, **args):
        if unavailable is not None:
            absent = page.get("unavailable_ids")
            if not isinstance(absent, list) or not all(isinstance(key, str) for key in absent):
                raise Failure("incomplete-id-check")
            if missing is not None and missing != set(absent):
                raise Failure("directory-changed")
            missing = set(absent)
        rows.extend(page[field])
        if page["next_cursor"] is None:
            if unavailable is not None:
                unavailable.update(missing)
            return rows
    return None


def binding(c):
    return [c.grant["resource"], c.grant["client_id"], c.subject, c.grant["issued"]]


def verify_link(db, c, records, events):
    # A newly registered client has a different pairwise subject. Compare immutable
    # source IDs only within a selected, authorized category before joining an archive.
    if enabled(db, "event") and events:
        sample = {item["event_id"] for item in (events[0], events[-1], events[len(events) // 2])}
        found = pages(
            c, "read_records", kind="events", versions_only=True, event_ids=sorted(sample), limit=100
        )
        if any(item["event_id"] in sample for item in found or []):
            return
    if enabled(db, "recording"):
        anchors = get(db, "anchors", [])
        if records:
            anchors = [
                (at, hashlib.sha256(rid.encode()).hexdigest())
                for at, rid in (records[0], records[-1], records[len(records) // 2])
            ]
        for at, digest in dict.fromkeys(tuple(item) for item in anchors):
            found = pages(c, "read_records", kind="recordings", start=at, limit=100)
            if any(hashlib.sha256(r["recording_id"].encode()).hexdigest() == digest for r in found or []):
                return
    raise Failure("account-mismatch")


def pinned(db):
    previous = get(db, "grant")
    if previous and len(previous) == 4 and urlsplit(previous[0]).path == RESOURCE:
        return previous
    return None


def bind(db, c):
    identity = binding(c)
    prior_grant = pinned(db)
    if prior_grant and prior_grant[:3] != identity[:3]:
        raise Failure("account-mismatch")
    if not c.subject:
        raise Failure("unverified-connection")
    zone = source_zone(c.zone)
    if (prior_grant or get(db, "account")) and archive_zone(db).key != zone.key:
        raise Failure("timezone-changed")
    mark(db, "timezone", zone.key)
    from channels import FEATURES, capabilities, invalidate, supported

    previous = capabilities(db)
    current = connection(c)
    if previous != current:
        invalidate(db, {key for key in FEATURES if supported(previous, key) != supported(current, key)})
        mark(db, "mcp_capabilities", current)
    if identity == get(db, "grant"):
        return
    if prior_grant and get(db, "account"):
        mark(db, "grant", identity)
        return
    account, records, events = legacy()
    prior = get(db, "account")
    if prior and account and prior != account:
        raise Failure("archive-changed")
    if prior or account:
        old = get(db, "grant", [])
        if not c.subject or old[:3] != identity[:3]:
            verify_link(db, c, records, events)
    else:
        import secrets

        account = secrets.token_hex(32)
    db.execute("DELETE FROM queue WHERE kind!='transcript'")
    db.execute("DELETE FROM cache WHERE kind IN ('coverage','segments')")
    mark(db, "account", account or prior)
    mark(db, "grant", identity)
    mark(db, "first", get(db, "first", str(today(zone))))


def discard(db, kind, key):
    for table in ("cache", "snapshots", "queue"):
        changed = db.execute(f"DELETE FROM {table} WHERE kind=? AND key=?", (kind, key)).rowcount
        if changed:
            mark(db, "dirty", True)


def existing(db, kind):
    return {key for (key,) in db.execute("SELECT key FROM cache WHERE kind=?", (kind,))}


def memory_rows(db, kind, rows) -> set[str]:
    written = set()
    if kind == "graph":
        if not rows or len({item.get("revision") for item in rows}) != 1:
            raise Failure("graph-version")
        graph = {
            field: sorted((v for item in rows for v in item[field]), key=encode)
            for field in ("nodes", "edges")
        }
        put(db, "graph", "current", graph, versions=True)
        written.add("current")
    elif kind in ("people", "life_events"):
        people = kind == "people"
        for item in rows:
            # A chapter reference and its narrative belong to different local selections.
            record = {k: v for k, v in item.items() if k != "chapters"}
            key = (item.get("person_id") or item.get("memory_id")) if people else item.get("event_id")
            if not key:
                key = "unidentified-" + hashlib.sha256(encode(record).encode()).hexdigest()
            written.add(key)
            put(db, "person" if people else "life", key, record, versions=True)
    elif kind in ("day", "month", "year"):
        for row in rows:
            if row["level"] != kind:
                raise Failure("chapter-level")
            key = row.get("memory_id") or kind + "/" + row["period"]
            written.add(key)
            put(db, "chapter", key, {k: v for k, v in row.items() if k != "events"}, versions=True)
    else:
        for item in rows:
            letter = kind.startswith("letter")
            field = "letter" if letter else "portrait"
            if field not in item or ("portrait" if letter else "letter") in item:
                raise Failure("unexpected-memory-fields")
            if kind in ("portrait", "letter"):
                key = "current"
                dest = "letter" if letter else "current"
            else:
                dest = "letter" if letter else "profile"
                if letter and not item["letter"]:
                    continue
                sid = (
                    item.get("snapshot_id")
                    or item.get("as_of")
                    or hashlib.sha256(encode(item).encode()).hexdigest()
                )
                key = "snapshot/" + sid if letter else sid
            written.add(key)
            put(db, dest, key, item, versions=True)

    return written


def memories(db, c):
    import memory_sync

    memory_sync.refresh(db, c)


def event_page(c, **filters):
    args = dict(kind="events", full_text=True, limit=100, **filters)
    if "activity:read" in c.scopes:
        args["include_scenes"] = False
    rows = pages(c, "read_records", **args)
    if rows is None or any(r.get("summary_partial") for r in rows):
        raise Failure("incomplete-events")
    return rows


def save_events(db, rows):
    for row in rows:
        # Keep scene and task projections out of events, including during a wider grant.
        clean = {
            k: row[k]
            for k in (
                "event_id",
                "recording_id",
                "started_at",
                "ended_at",
                "title",
                "summary",
                "short_summary",
                "summary_partial",
                "revision",
                "edit_revision",
                "local_time",
            )
            if k in row
        }
        clean.setdefault("summary_partial", False)
        put(db, "event", row["event_id"], clean)


def transcript(c, rid, expected):
    args = dict(recording_id=rid, format="compact", limit=1000)
    if expected is not None:
        args["expected_version"] = expected
    rows = []
    version = None
    seen = set()
    while True:
        page = c.call("read_transcript", **args)
        status = page["status"]
        if status in ("pending", "review_pending", "unavailable"):
            return dict(status=status)
        if status == "version_changed" or page.get("recording_id", rid) != rid:
            raise Failure("transcript-version-changed")
        identity = (page["transcript_version"], status, page.get("transcript_revision"))
        if (expected is not None and expected != identity[0]) or (version and version != identity):
            raise Failure("transcript-version-changed")
        version = identity
        columns = page["columns"]
        if (
            not isinstance(columns, list)
            or len(set(columns)) != len(columns)
            or not {"start_ms", "end_ms", "text"}.issubset(columns)
        ):
            raise Failure("transcript-columns")
        for values in page["rows"]:
            if not isinstance(values, list) or len(columns) != len(values):
                raise Failure("transcript-row")
            rows.append(dict(zip(columns, values, strict=True)))
        cursor = page["next_cursor"]
        if cursor is None:
            return dict(version=version[0], status=status, revision=version[2], rows=rows)
        if not cursor or encode(cursor) in seen or not page["rows"] or len(seen) >= 10000:
            raise Failure("transcript-cursor")
        seen.add(encode(cursor))
        args["cursor"] = cursor


def save_recording(db, c, row):
    rid = row["recording_id"]
    keys = ["started_at", "ended_at", "duration_ms", "recording_id", "revision", "updated_at"]
    if enabled(db, "transcript"):
        keys.extend(["transcript_version", "transcript_status", "transcript_revision"])
    put(db, "recording", rid, {k: row[k] for k in keys if k in row})
    if not enabled(db, "transcript"):
        return
    # The recording can stay unchanged while moderation replaces the visible words.
    signature = encode([row.get("transcript_" + k) for k in ("status", "version", "revision")])
    prior = db.execute("SELECT args,state FROM queue WHERE kind='transcript' AND key=?", (rid,)).fetchone()
    status = row.get("transcript_status")
    if status in ("review_pending", "pending", "unavailable"):
        data = dict(status=status)
    elif (
        prior
        and prior == (signature, status)
        and row.get("transcript_revision")
        and db.execute("SELECT 1 FROM cache WHERE kind='transcript' AND key=?", (rid,)).fetchone()
    ):
        if status == "ready":
            return
        data = dict(status=status)
    else:
        data = transcript(c, rid, row.get("transcript_version"))
    if "rows" in data:
        if (
            row.get("transcript_revision")
            and data["revision"] != row["transcript_revision"]
            or status
            and status != data["status"]
        ):
            raise Failure("transcript-version-changed")
        put(db, "transcript", rid, data)
    elif data["status"] == "review_pending" or (
        data["status"] in ("pending", "unavailable") and (not prior or prior[0] != signature)
    ):
        # A superseded moderation decision must not leave old words in local search.
        discard(db, "transcript", rid)
    db.execute(
        "INSERT OR REPLACE INTO queue(kind,key,args,checked,state) VALUES('transcript',?,?,?,?)",
        (rid, signature, int(time.time()), data["status"]),
    )
    if not prior or prior[1] != data["status"]:
        mark(db, "dirty", True)


def records_on(db, c, kind, stamp):
    rows = pages(c, "read_records", kind=kind, start=stamp, limit=100)
    zone = source_zone(c.zone)
    if rows is None or any(str(day(row["started_at"], zone)) != stamp for row in rows):
        raise Failure("invalid-record-window")
    if kind == "recordings":
        for row in rows:
            save_recording(db, c, row)
    else:
        put(
            db,
            "activities",
            stamp,
            [
                {
                    k: row[k]
                    for k in ("activity_id", "started_at", "ended_at", "scenes", "scene_ids", "scene_status")
                    if k in row
                }
                for row in rows
            ],
        )
    return rows


def sounds(db, c, stamp):
    rows = pages(c, "list_sound_clips", "clips", day=stamp)
    if rows is None:
        raise Failure("sounds-unavailable")
    put(db, "clips", stamp, rows)


def todos(db, c, **args):
    rows = pages(c, "list_todos", "todos", status="all", limit=100, **args)
    if rows is None:
        raise Failure("todos-unavailable")
    # A task edited during pagination can appear again later in the same response.
    links = enabled(db, "event")
    latest = {}
    for todo in rows:
        key = todo.get("todo_id")
        updated = todo.get("updated_at")
        if not isinstance(key, str) or not key or type(updated) is not int or updated < 0:
            raise Failure("invalid-todo")
        if key in latest and latest[key]["updated_at"] > updated:
            continue
        if not links:
            todo = {k: v for k, v in todo.items() if k not in ("event_id", "recording_id", "source_kind")}
        latest[key] = todo
    for key, todo in latest.items():
        put(db, "todo", key, todo, versions=True)
    return list(latest.values())


def library(db, c):
    import reconcile

    reconcile.refresh(db, c)
