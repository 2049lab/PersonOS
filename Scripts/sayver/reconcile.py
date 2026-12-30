"""Reconcile ordinary, complete reads. Persist dates and versions, never page tokens."""

from __future__ import annotations

import time
from datetime import date, datetime

import collect
from channels import can_collect
from collect import DAY, START, day, discard, get, mark, pages
from mcp import Failure, source_zone

BATCH = 100
HISTORY_DAYS = 3
RECHECK_SECONDS = 6 * 3600
OVERLAP_MS = 60_000
DATED = ("event", "recording", "activities", "clips")
EVENT_FIELDS = ("recording_id", "started_at", "ended_at", "revision", "edit_revision")


def midnight(stamp, zone):
    return round(datetime.combine(stamp, datetime.min.time(), zone).timestamp() * 1000)


def batches(keys):
    values = sorted(keys)
    for offset in range(0, len(values), BATCH):
        yield values[offset : offset + BATCH]


def indexed(rows, kind):
    field = kind + "_id"
    if rows is None or any(not isinstance(item.get(field), str) or not item[field] for item in rows):
        raise Failure("incomplete-" + kind)
    result = {item[field]: item for item in rows}
    if len(result) != len(rows):
        raise Failure("duplicate-" + kind)
    return result


def check_ids(db, c, kind, keys, *, text=False):
    """A missing day is only a hint. A known ID might now belong to another date."""
    result = {}
    for batch in batches(keys):
        missing = set()
        args = {kind + "_ids": batch, "unavailable": missing}
        if text:
            rows = collect.event_page(c, **args)
        else:
            if kind == "event":
                args["versions_only"] = True
            rows = pages(c, "read_records", kind=kind + "s", limit=BATCH, **args)
        found = indexed(rows, kind)
        if found.keys() & missing or found.keys() | missing != set(batch):
            raise Failure("directory-changed")
        for key in missing:
            discard(db, kind, key)
            if kind == "recording":
                discard(db, "transcript", key)
        result.update(found)
    return result


def event_version(item):
    if not item.get("recording_id") or not all(type(item.get(field)) is int for field in EVENT_FIELDS[1:]):
        raise Failure("invalid-event-version")
    return tuple(item[k] for k in EVENT_FIELDS)


def events(db, c, stamp):
    rows = pages(c, "read_records", kind="events", versions_only=True, start=str(stamp), limit=BATCH)
    versions = indexed(rows, "event")
    zone = source_zone(c.zone)
    if any(day(r["started_at"], zone) != stamp for r in rows):
        raise Failure("invalid-record-window")
    local = {
        key: tuple(fields)
        for key, *fields in db.execute(
            """
            SELECT key,json_extract(body,'$.recording_id'),json_extract(body,'$.started_at'),
                   json_extract(body,'$.ended_at'),json_extract(body,'$.revision'),json_extract(body,'$.edit_revision')
              FROM cache WHERE kind IN ('event','recording') AND kind='event'
               AND json_extract(body,'$.started_at')>=? AND json_extract(body,'$.started_at')<?
            """,
            (midnight(stamp, zone), midnight(stamp + DAY, zone)),
        )
    }
    versions.update(check_ids(db, c, "event", local.keys() - versions.keys()))
    changed = [key for key, item in versions.items() if event_version(item) != local.get(key)]
    bodies = check_ids(db, c, "event", changed, text=True)
    for key, item in bodies.items():
        if (
            event_version(item) != event_version(versions[key])
            or item.get("summary_partial") is not False
            or "summary" not in item
            or "title" not in item
        ):
            raise Failure("event-version-changed")
    collect.save_events(db, bodies.values())


def recordings(db, c, stamp):
    zone = source_zone(c.zone)
    local = {
        key
        for (key,) in db.execute(
            """
        SELECT key FROM cache WHERE kind IN ('event','recording') AND kind='recording'
          AND json_extract(body,'$.started_at')>=? AND json_extract(body,'$.started_at')<?
        """,
            (midnight(stamp, zone), midnight(stamp + DAY, zone)),
        )
    }
    items = indexed(collect.records_on(db, c, "recordings", str(stamp)), "recording")
    for row in check_ids(db, c, "recording", local - items.keys()).values():
        collect.save_recording(db, c, row)


def pending(db, c):
    # Retry old unfinished recordings without opening every old recording directory.
    keys = [
        key
        for (key,) in db.execute(
            """
        SELECT key FROM queue INDEXED BY awaiting_text WHERE kind='transcript'
          AND state IN ('pending','processing','unavailable','review_pending')
          AND checked<=? ORDER BY checked,key LIMIT ?
        """,
            (int(time.time()) - 60, BATCH),
        )
    ]
    for row in check_ids(db, c, "recording", keys).values():
        collect.save_recording(db, c, row)


def local_dates(db, kind, first, last, zone, limit=None):
    if kind in ("event", "recording"):
        rows = db.execute(
            """
            SELECT json_extract(body,'$.started_at') AS ms FROM cache
              WHERE kind IN ('event','recording') AND kind=? AND ms>=? AND ms<? ORDER BY ms DESC
            """,
            (kind, midnight(first, zone), midnight(last + DAY, zone)),
        )
        dates = (day(ms, zone) for (ms,) in rows)
    else:
        rows = db.execute(
            "SELECT key FROM cache WHERE kind=? AND key BETWEEN ? AND ? ORDER BY key DESC",
            (kind, str(first), str(last)),
        )
        dates = (date.fromisoformat(key) for (key,) in rows)
    found = set()
    for stamp in dates:
        found.add(stamp)
        if limit and len(found) >= limit:
            break
    return found


def windows(db, c, kinds, first, last, *, history=False):
    """Merge source dates with the local date index, including dates that went empty."""
    args = dict(start=str(first), end=str(last), limit=HISTORY_DAYS if history else BATCH)
    days = []
    for page in collect.read_pages(c, "list_days", "days", **args):
        if len(page["days"]) > args["limit"]:
            raise Failure("incomplete-days")
        days.extend(page["days"])
        more = page["next_cursor"] is not None
        if not more or history and len(days) >= HISTORY_DAYS:
            break
    else:
        raise Failure("days-unavailable")
    work = {}
    for item in days:
        stamp = date.fromisoformat(item["day"])
        if not first <= stamp <= last or stamp in work:
            raise Failure("invalid-day")
        counts = {
            "event": item.get("events"),
            "recording": item.get("recordings"),
            "activities": item.get("scenes", item.get("events")),
            "clips": item.get("clips"),
        }
        work[stamp] = {k for k in kinds if counts[k]}
    zone = source_zone(c.zone)
    for kind in kinds:
        for stamp in local_dates(db, kind, first, last, zone, HISTORY_DAYS + 1 if history else None):
            work.setdefault(stamp, set()).add(kind)
    ordered = sorted(work, reverse=True)
    if history:
        more |= len(ordered) > HISTORY_DAYS
        ordered = ordered[:HISTORY_DAYS]
    for stamp in ordered:
        selected = work[stamp]
        if "event" in selected:
            events(db, c, stamp)
        if "recording" in selected:
            recordings(db, c, stamp)
        if "activities" in selected:
            collect.records_on(db, c, "scenes", str(stamp))
        if "clips" in selected:
            collect.sounds(db, c, str(stamp))
    if more and ordered and ordered[-1] > START:
        return str(ordered[-1] - DAY)
    return None


def dated(db, c, kinds):
    today = collect.today(source_zone(c.zone))
    now = int(time.time())
    previous = {k: get(db, "dated:" + k) for k in kinds}
    new = {k for k in kinds if not previous[k]}
    known = kinds - new
    if new:
        windows(db, c, new, START, today)
    if known:
        first = max(START, min([today] + [date.fromisoformat(previous[k]) for k in known]) - 2 * DAY)
        windows(db, c, known, first, today)
        if first > START and now >= get(db, "history_due", 0):
            last = min(first - DAY, date.fromisoformat(get(db, "history_before") or str(first - DAY)))
            before = windows(db, c, known, START, last, history=True)
            mark(db, "history_before", before)
            mark(db, "history_due", 0 if before else now + RECHECK_SECONDS)
    else:
        mark(db, "history_before", None)
        mark(db, "history_due", now + RECHECK_SECONDS)
    if "recording" in known and can_collect(db, "transcript"):
        pending(db, c)
    for kind in kinds:
        mark(db, "dated:" + kind, str(today))


def tasks(db, c):
    now = int(time.time())
    state = get(db, "todo_check", {})
    since = state.get("updated", 0)
    rows = collect.todos(db, c, updated_since=max(0, since - OVERLAP_MS))
    seen = indexed(rows, "todo")
    if not state:
        for key in collect.existing(db, "todo") - seen.keys():
            discard(db, "todo", key)
        state["due"] = now + RECHECK_SECONDS
    elif now >= state["due"]:
        keys = [
            r[0]
            for r in db.execute(
                "SELECT key FROM cache WHERE kind='todo' AND key>? ORDER BY key LIMIT ?",
                (state.get("after", ""), BATCH + 1),
            )
        ]
        check = set(keys[:BATCH]) - seen.keys()
        if check:
            found = indexed(collect.todos(db, c, todo_ids=sorted(check)), "todo")
            if found.keys() - check:
                raise Failure("invalid-todo-batch")
            for key in check - found.keys():
                discard(db, "todo", key)
        state["after"] = keys[BATCH - 1] if len(keys) > BATCH else ""
        state["due"] = 0 if state["after"] else now + RECHECK_SECONDS
    state["updated"] = max([since] + [r["updated_at"] for r in rows])
    mark(db, "todo_check", state)


def refresh(db, c):
    kinds = {kind for kind in DATED if can_collect(db, kind)}
    if kinds:
        with db:
            dated(db, c, kinds)
    if can_collect(db, "todo"):
        with db:
            tasks(db, c)
