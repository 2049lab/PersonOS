"""Index only the owner's own words alongside their readable originals."""
from __future__ import annotations

from contextlib import closing
import json

from story_index import ORIGINAL_PAGE, source as render, time_range
from story_sources import digest, readonly

GROUP_PAGE = 30
EVENT_FIELDS = frozenset(("id", "source", "name", "kind", "quote", "horizon", "at"))


def _events(batch):
    if not any(row.get("owner_turns") for row, _ in batch):
        return
    from timem_directions import observe

    for row, original in batch:
        source, name, _, _, body, _, _ = original
        for turn in row.get("owner_turns", ()):
            text = turn["text"]
            start = turn.get("start")
            if start is None:
                start = body.find(text)
                if start != body.rfind(text):
                    continue
            if start < 0 or not text or not body.startswith(text, start):
                continue
            for event in observe(source, name, turn):
                quote = event["quote"]
                if not quote or event["source"] != source:
                    continue
                # The model strips whitespace after locating a sentence. Keep its own
                # occurrence even if another identical sentence falls on a different page.
                position = event.get("position")
                if position is None:
                    position = text.find(quote)
                    if position != text.rfind(quote):
                        continue
                if not 0 <= position < len(text):
                    continue
                while position < len(text) and text[position].isspace():
                    position += 1
                if not text.startswith(quote, position):
                    continue
                event["absolute"] = start + position
                if scope := row.get("attribution_scope"):
                    event["review"] = digest(scope + event["id"])[:24]
                page = (start + position) // ORIGINAL_PAGE
                yield event["id"], source, event["at"], page, json.dumps(
                    event, ensure_ascii=False, allow_nan=False, separators=(",", ":")
                )


def index_originals(db, rows):
    """Render each original once. Both projections stage this database before publication."""
    db.execute("""create table evolution(
        id text not null, source text not null, at real not null, page integer not null,
        payload text not null, primary key(id,source)) without rowid""")
    for start in range(0, len(rows), 32):
        batch = [(row, render(row)) for row in rows[start:start + 32]]
        db.executemany("insert into originals values(?,?,?,?,?,?,?)", (item for _, item in batch))
        db.executemany("insert into evolution values(?,?,?,?,?)", _events(batch))
        yield from batch
    db.execute("create index evolution_by_date on evolution(at)")
    from attribution_review import index_contacts, index_passages
    index_contacts(db, rows)
    index_passages(db, rows)


def _locate(db, groups):
    """Resolve the returned page in one lookup, independently of the number of citations."""
    events = [event for group in groups for stage in group["stages"] for event in stage["events"]]
    if not events:
        return
    positions = {(key, source): (page, native) for key, source, page, native in db.execute("""
        select e.id,e.source,e.page,o.original from evolution e join originals o on o.id=e.source
        where e.id in (select value from json_each(?))
    """, (json.dumps([e["id"] for e in events]),))}
    for event in events:
        page, native = positions[event["id"], event["source"]]
        # Local grouping hints must not escape into the reader or another consumer.
        for key in event.keys() - EVENT_FIELDS:
            del event[key]
        event["offset"] = page
        if native:
            event["original"] = native


def read(path, stamp, request):
    if not path.is_file() or path.is_symlink():
        return dict(status="waiting")
    from timem_directions import directions

    with closing(readonly(path)) as db:
        db.execute("begin")
        if db.execute("select stamp from state").fetchone()[0] != stamp:
            return dict(status="changed")
        window, bounds = time_range("at", request.get("start"), request.get("end"))
        rows = db.execute(f"select payload from evolution where {window} order by at,id,source", bounds)
        events = (json.loads(data) for data, in rows)
        query = request.get("query", "")
        from memory_attribution import load
        from attribution_review import grouped_projects
        assigned = []
        intentions = request.get("mode") == 3
        if not intentions and (projects := load(path.parents[2]).get("projects")):
            assigned, events = grouped_projects(db, events, projects, request)
        groups = assigned + directions(events, query, intentions_only=intentions)
        offset = max(0, int(request.get("offset", 0)))
        page = groups[offset:offset + GROUP_PAGE]
        _locate(db, page[max(0, len(assigned) - offset):])
        result = dict(status="ready", stamp=stamp, groups=page, more=offset + GROUP_PAGE < len(groups))
        if offset == 0 and request.get("mode") != 3:
            from story_reflection import read as read_reflections
            if reflections := read_reflections(db, path, stamp, request):
                result["reflections"] = reflections
        return result
