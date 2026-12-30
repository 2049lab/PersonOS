"""Disposable local read model. Only authorized native TiMem records form links."""

from __future__ import annotations

import json
import math
import re
import sqlite3
from contextlib import closing
from datetime import datetime

from story_sources import APP, USER, readonly

NAMES = {
    "knowledge": "知识卡",
    "course": "课程",
    "records": "记录",
    "image": "照片",
    "video": "视频",
    "Feishu": "飞书",
    "PersonOS": "手记",
}
PAGE = 200
ORIGINAL_PAGE = 8000


def caption(text):
    return re.sub(r"\s+", " ", text.removeprefix("[reference] ")).strip(" #\n\t")[:72]


def moment(value):
    return datetime.fromisoformat(value).timestamp()


def records(k):
    from kristal.api.common import Caller

    domain = k.account_domain
    rt = k.runtime.pipeline
    scope = k.services.context.read.scope(Caller(APP, domain, USER, None, "aksk"), None)
    allowed = scope.readable_scope()
    after = None
    owners = {}
    while allowed.label_ids:
        page = rt.memories.by_time(
            domain,
            USER,
            "timem_stories",
            list(allowed.label_ids),
            None,
            None,
            ["story"],
            PAGE,
            list(allowed.exclude),
            "desc",
            after,
        )
        readable = [r for r in page if scope.classify(r)[0] == "readable"]
        missing = list({sid for r in readable for sid, _ in r.sources} - owners.keys())
        for i in range(0, len(missing), PAGE):
            for seg in rt.reader.segments_by_ids(scope.key, missing[i : i + PAGE], light=True):
                ids = {s["item_id"] for s in seg.sources}
                if not seg.superseded and len(ids) == 1:
                    owners[seg.segment_id] = ids.pop()
        for rec in readable:
            if all(sid in owners for sid, _ in rec.sources):
                yield rec.data, owners
        if len(page) < PAGE:
            break
        after = page[-1].time_key


def source(row):
    meta = row["origin"]
    name = "AI 会话" if meta["subtype"] == "agent.session" else NAMES.get(meta["library"], meta["library"])
    if meta["library"] == "PersonOS" and meta["subtype"] not in ("agent.session", "note"):
        name = "网页剪藏" if meta.get("channel") == "browser" else "PersonOS"
    stamp = moment(row["at"])
    body = row["text"] or "\n".join(t["at"] + "  " + t["role"] + "  " + t["text"] for t in row["turns"])
    note = ""
    if "details" in row:
        info = row["details"]
        labels = " · ".join(info["labels"])
        note = "本机识别" if info["readable"] else "无法读取画面"
        if "passages" in info:
            kinds = {p["kind"] for p in info["passages"]}
            sources = [label for kind, label in (("description", "图片描述"), ("ocr", "画面文字"))
                       if kind in kinds]
            note = " · ".join(sources) or ("暂无描述或画面文字" if info["readable"] else note)
        if meta["frame"] is not None:
            note += " · %.2f 秒处单帧" % meta["frame"]
        if meta["clock"] == "file_created":
            note += " · 文件创建时间"
        if labels:
            body = (body + "\n画面分类  " + labels).strip()
    title = caption(meta["title"] or body) or name
    return row["external"], name, stamp, title, body, meta.get("original"), note


def index_speakers(db, rows):
    # Kept separate from originals, full-text search, agent excerpts and memory production.
    db.execute("CREATE TABLE phone_speakers(original_id TEXT PRIMARY KEY, labels TEXT NOT NULL)")
    db.executemany(
        "INSERT INTO phone_speakers VALUES (?,?)",
        ((r["external"], json.dumps(r["phone_speakers"], ensure_ascii=False)) for r in rows if r.get("phone_speakers")),
    )


def phone_labels(db, items):
    offsets = {r["id"]: r.pop("clip_start") for r in items}
    labels = db.execute(
        "SELECT original_id,labels FROM phone_speakers WHERE original_id IN (SELECT value FROM json_each(?))",
        (json.dumps(list(offsets)),),
    )
    by_id = {key: json.loads(value) for key, value in labels}
    for item in items:
        key = item["id"]
        start = offsets[key]
        if item["names"] == "Hi" and key in by_id:
            item["speakerNames"] = {
                str(int(pos) - start): name for pos, name in by_id[key].items()
                if start <= int(pos) < start + len(item["summary"])
            }


def publish(path, stamp, rows, k, native, counts):
    from story_evolution import index_originals

    temp = path.with_suffix(".part")
    temp.unlink(missing_ok=True)
    with closing(sqlite3.connect(temp)) as db:
        db.executescript("""
          CREATE TABLE state(stamp TEXT, stats TEXT);
          CREATE TABLE originals(id TEXT PRIMARY KEY, name TEXT, at REAL, title TEXT,
                                 body TEXT, original TEXT, note TEXT);
          CREATE TABLE stories(id TEXT PRIMARY KEY, title TEXT, at REAL, names TEXT,
                               amount INTEGER, mixed INTEGER);
          CREATE TABLE steps(story TEXT, at REAL, phase TEXT, body TEXT, source TEXT, locator TEXT);
        """)
        titles = {orig[0]: (orig[1], orig[3]) for _, orig in index_originals(db, rows)}
        index_speakers(db, rows)
        origins = {row["origin"]["library"] + "|" + row["origin"]["item"]: row["external"] for row in rows}
        item_ids = {item: origins[m["library"] + "|" + m["item"]] for item, m in native.items()}
        counts["total"] = len(rows)
        for name, amount in db.execute("SELECT name,count(*) FROM originals GROUP BY name"):
            counts["source." + name] = amount
        counts["native"] = len(set(item_ids.values()))
        used = set()
        for data, owners in records(k):
            counts["groups"] += 1
            steps = []
            for hit in data["hits"]:
                (sid,) = hit["segments"]
                key = item_ids[owners[sid]]
                part = hit["data"]
                steps.append(
                    (
                        data["story_id"],
                        moment(part["at"]),
                        part["phase"],
                        hit["text"].removeprefix("[reference] "),
                        key,
                        " · ".join(str(x) for x in part.get("locators", []) if x),
                    )
                )
            steps.sort(key=lambda t: t[1])
            keys = list(dict.fromkeys(s[4] for s in steps))
            # Several chunks of the same file don't establish a new story.
            if len(keys) < 2:
                continue
            used.update(keys)
            names = list(dict.fromkeys(titles[key][0] for key in keys))
            title = next(
                (
                    titles[key][1]
                    for key in reversed(keys)
                    if titles[key][0] not in ("照片", "视频", "Hi") and len(titles[key][1]) >= 4
                ),
                caption(data["overview"]) or titles[keys[-1]][1],
            )
            mixed = len(names) > 1
            counts["stories"] += 1
            counts["mixed"] += int(mixed)
            counts["visualLinks"] += int(mixed and bool({"照片", "视频"}.intersection(names)))
            db.execute(
                "INSERT INTO stories VALUES(?,?,?,?,?,?)",
                (data["story_id"], title, steps[-1][1], " · ".join(names), len(keys), mixed),
            )
            db.executemany("INSERT INTO steps VALUES(?,?,?,?,?,?)", steps)
        counts["linkedSources"] = len(used)
        db.execute("INSERT INTO state VALUES(?,?)", (stamp, json.dumps(counts)))
        db.executescript("""
          CREATE INDEX steps_by_story ON steps(story,at);
          CREATE INDEX steps_by_date ON steps(at,story);
          CREATE INDEX stories_by_title ON stories(title);
          CREATE INDEX stories_by_date ON stories(at DESC,id);
          CREATE INDEX originals_by_date ON originals(at DESC,id);
        """)
        db.commit()
    temp.replace(path)


def time_range(column, start, end):
    """Build a half-open window on a trusted timestamp column in Unix seconds."""
    terms, values = [], []
    for operator, value in ((">=", start), ("<", end)):
        if value is None:
            continue
        if type(value) not in (float, int) or not math.isfinite(value):
            raise ValueError("Expected a finite Unix timestamp")
        terms.append(f"{column} {operator} ?")
        values.append(value)
    return " AND ".join(terms) or "1", values


def _daily_counts(db, window, bounds):
    # Stream the date index backwards. Resolve midnight once per local day so
    # daylight-saving transitions do not split a day into multiple buckets.
    days = []
    for (at,) in db.execute(f"SELECT at FROM originals WHERE {window} ORDER BY at DESC", bounds):
        if not days or at < days[-1]["at"]:
            if len(days) == 5000:
                break
            midnight = datetime.fromtimestamp(at).replace(hour=0, minute=0, second=0, microsecond=0, fold=0)
            days.append(dict(at=midnight.timestamp(), count=0))
        days[-1]["count"] += 1
    return days[::-1]


def _axis_parents(db, axis, window, bounds):
    threads = [r["id"] for r in axis if r["kind"] == "thread"]
    matters = [r["id"] for r in axis if r["kind"] == "matter"]
    if not threads or not matters or "child" not in {r["name"] for r in db.execute("PRAGMA table_info(steps)")}:
        return {}
    parents = {}
    for child, thread in db.execute(f"""
        SELECT child,story FROM steps WHERE {window}
          AND story IN (SELECT value FROM json_each(?))
          AND child IN (SELECT value FROM json_each(?))
        GROUP BY child,story ORDER BY max(at) DESC,story
    """, (*bounds, json.dumps(threads), json.dumps(matters))):
        parents.setdefault(child, thread)
    return parents


def memory_axis(path, stamp, *, formal, start=None, end=None):
    """Place dated spans and original counts on the same visible snapshot."""
    if not path.is_file() or path.is_symlink():
        return dict(status="waiting")
    with closing(readonly(path)) as db:
        db.row_factory = sqlite3.Row
        db.execute("BEGIN")
        if db.execute("SELECT stamp FROM state").fetchone()[0] != stamp:
            return dict(status="changed")
        window, bounds = time_range("at", start, end)
        kind = "s.kind" if formal else "'thread'"
        # Reserve half of each kind for long spans and fill the rest by recency.
        rows = db.execute(f"""
            WITH spans AS (
                SELECT story, min(at) AS first, max(at) AS last
                FROM steps WHERE {window} GROUP BY story
            ), duration AS (
                SELECT story, first, last, {kind} AS kind,
                       row_number() OVER (PARTITION BY {kind} ORDER BY last-first DESC,last DESC,story) AS longest
                FROM spans JOIN stories s ON s.id=story
                WHERE {kind} IN ('thread','goal','matter','person')
            ), ranked AS (
                SELECT *, row_number() OVER (PARTITION BY kind ORDER BY (longest<=24) DESC,last DESC,story) AS rank
                FROM duration
            )
            SELECT story AS id,substr(s.title,1,64) AS title,r.kind,first AS start,last AS end
            FROM ranked r JOIN stories s ON s.id=story WHERE rank<=48 ORDER BY first,last,story
        """, bounds)
        axis = [dict(row) for row in rows]
        parents = _axis_parents(db, axis, window, bounds) if formal else {}
        for row in axis:
            row["parent"] = parents.get(row["id"])
        return dict(status="ready", stamp=stamp, axis=axis, density=_daily_counts(db, window, bounds))


def insight_sources(path, stamp, excluded, *, start=None, end=None):
    """Return a bounded sample of current originals for on-device topic discovery."""
    if not isinstance(excluded, list) or not all(isinstance(key, str) for key in excluded):
        raise ValueError("An explicit visibility filter is required")
    if not path.is_file() or path.is_symlink():
        return dict(status="waiting")
    with closing(readonly(path)) as db:
        db.row_factory = sqlite3.Row
        db.execute("BEGIN")
        if db.execute("SELECT stamp FROM state").fetchone()[0] != stamp:
            return dict(status="changed")
        # Both index editions have the same originals schema and date index.
        # Keep excerpts on page zero so citations resolve to the same passage.
        window, bounds = time_range("at", start, end)
        rows = db.execute(f"""
            SELECT id AS source, name, at, substr(title,1,100) AS title,
                   substr(body,1,640) AS body, original, note, '' AS phase
              FROM originals WHERE {window} AND body != ''
               AND (original IS NULL OR original NOT IN (SELECT value FROM json_each(?)))
             ORDER BY at DESC,id LIMIT 400
        """, (*bounds, json.dumps(excluded)))
        return dict(status="ready", stamp=stamp, steps=[dict(row) for row in rows])


# A scoped reader reuses exactly the same published pages as the calling surface.
SUMMARY_LIMIT = 500
PUBLISHED_SUMMARIES = 4096
LIST_PAGE = 50


def related_page(read_page, request, related, *, read_summaries=None):
    """Preserve all literal pages. Only fill unused positions in the first page."""
    offset = max(0, int(request.get("offset", 0)))
    query = request.get("query", "").strip()
    if not related or not query or request.get("id") or offset >= LIST_PAGE:
        return read_page(request)
    first = read_page(dict(request, offset=0))
    if not first or first.get("status") != "ready":
        return first
    items = first["items"]
    if first.get("more") or len(items) >= LIST_PAGE:
        return read_page(request) if offset else first
    eligible = []
    # Atlas summary columns fit in one bounded query. Keep long excerpts on their normal pages.
    offsets = (0,) if read_summaries else range(0, SUMMARY_LIMIT, LIST_PAGE)
    for start in offsets:
        page = (read_summaries or read_page)(dict(request, query="", offset=start))
        if not page or page.get("status") != "ready" or page["stamp"] != first["stamp"]:
            return None
        eligible.extend(page["items"])
        if not page.get("more"):
            break
    extra = related(query, eligible, excluding={item["id"] for item in items}, limit=LIST_PAGE - len(items))
    return dict(first, items=(items + extra)[offset:])


def question_memories(path, stamp, request, *, formal, related=None):
    """Return summaries for the owner's panel. Never search or return underlying messages."""
    if not path.is_file() or path.is_symlink():
        return None
    query = request.get("query", "").strip()
    key = request.get("id")
    excluded = set(request.get("excluded") or [])
    with closing(readonly(path)) as db:
        db.row_factory = sqlite3.Row
        if db.execute("SELECT stamp FROM state").fetchone()[0] != stamp:
            return None
        # The legacy index has titles but no generated summaries or goal facets.
        columns = "kind, summary" if formal else "'thread' AS kind, '' AS summary"
        sql = f"SELECT id, title, names, at, amount, {columns} FROM stories"
        kinds = "'thread','goal','matter'"
        if key and request.get("action") == "saved_story":
            kinds += ",'person'"
        scope = f"SELECT * FROM ({sql}) WHERE kind IN ({kinds})"
        sql = scope
        args = []
        if key:
            sql += " AND id=?"
            args.append(key)
        elif query:
            sql += """ AND (instr(lower(title),lower(?)) OR instr(lower(summary),lower(?)))
                       ORDER BY instr(lower(title),lower(?))>0 DESC, at DESC, id"""
            args.extend([query] * 3)
        else:
            sql += " AND kind=? ORDER BY at DESC, id"
            args.append("goal" if request.get("mode") == 3 else "thread")
        # names is the union of all contributing libraries, including background evidence.
        buckets = {}
        limit = 4
        for row in db.execute(sql, args):
            if excluded.intersection(row["names"].split(" · ")):
                continue
            bucket = buckets.setdefault(row["kind"], [])
            if len(bucket) < limit:
                bucket.append(dict(row))
            if len(bucket) == limit and (not query or not formal):
                break
        # Keep the first match of each kind ahead of repeated hits from a single activity.
        items = [bucket[i] for i in range(limit) for bucket in buckets.values() if i < len(bucket)]
        if related and len(items) < limit and query and not key and request.get("action") == "question":
            eligible = []
            for record in db.execute(scope + " ORDER BY at DESC,id"):
                if not excluded.intersection(record["names"].split(" · ")):
                    eligible.append(dict(record))
                    if len(eligible) == (PUBLISHED_SUMMARIES if formal else SUMMARY_LIMIT):
                        break
            items += related(query, eligible, excluding={r["id"] for r in items}, limit=limit - len(items))
        return dict(status="ready", stamp=stamp, items=items[:limit])


def read(path, stamp, request):
    if not path.exists():
        return None
    with closing(readonly(path)) as db:
        db.row_factory = sqlite3.Row
        saved, stats = db.execute("SELECT stamp,stats FROM state").fetchone()
        if stamp != saved:
            return None
        response = dict(status="ready", stamp=stamp, stats=json.loads(stats))
        if request.get("action") in ("sync", "status"):
            return response
        offset = max(0, int(request.get("offset", 0)))
        key = request.get("id")
        mode = request.get("mode", 0)
        q = request.get("query", "").strip()
        window, bounds = time_range("at" if mode == 2 else "s.at", request.get("start"), request.get("end"))
        if key:
            if mode == 2:
                # Split long originals only at display time. Keep every character.
                row = db.execute(
                    "SELECT name,at,title,original,note,body FROM originals WHERE id=?", (key,)
                ).fetchone()
                if not row:
                    return dict(response, steps=[], more=False)
                body = row["body"]
                start = offset * ORIGINAL_PAGE
                return dict(
                    response,
                    steps=[
                        dict(
                            name=row["name"],
                            at=row["at"],
                            title=row["title"],
                            body=body[start : start + ORIGINAL_PAGE],
                            original=row["original"],
                            phase="",
                            note=row["note"],
                            source=key,
                        )
                    ],
                    more=start + ORIGINAL_PAGE < len(body),
                )
            order = "s.at DESC,s.rowid DESC" if request.get("newest") is True else "s.at,s.rowid"
            rows = db.execute(
                f"""SELECT o.name,s.at,o.title,o.original,o.note,s.phase,s.body,s.source
                FROM steps s JOIN originals o ON o.id=s.source
                WHERE s.story=? AND {window} ORDER BY {order} LIMIT 41 OFFSET ?""",
                (key, *bounds, offset),
            ).fetchall()
            return dict(response, steps=[dict(r) for r in rows[:40]], more=len(rows) > 40)

        if mode == 2 and request.get("action") == "phone_originals":
            # Apply current native channel policy before paging, even for older indexes.
            # Media edits and source withdrawals are also checked by stories.dispatch.
            rows = db.execute(
                f"""SELECT id, title, at, name AS names, 1 AS amount,
                          substr(body, max(1, instr(lower(body),lower(?1))-1200), 8000) AS summary
                   FROM originals
                   WHERE (original IS NULL OR original NOT IN (SELECT value FROM json_each(?2)))
                   AND {window} AND instr(lower(title||' '||name||' '||body),lower(?1))
                   ORDER BY at DESC,id LIMIT 51 OFFSET ?""",
                (q, json.dumps(request["excluded"]), *bounds, offset),
            ).fetchall()
            return dict(response, items=[dict(r) for r in rows[:50]], more=len(rows) > 50)
        if mode == 2 and request.get("action") in ("library", "phone_library"):
            # A single page of bounded excerpts. PersonOS originals and media have
            # their own controls and must not be readable via a second route.
            rows = db.execute(
                f"""SELECT id, title, at, name AS names, 1 AS amount,
                          max(0, instr(lower(body),lower(?1))-1201) AS clip_start,
                          substr(body, max(1, instr(lower(body),lower(?1))-1200), 8000) AS summary
                   FROM originals WHERE name IN ('Hi', 'REDoc', 'Sayver', '飞书', '知识卡', '课程', '记录')
                   AND {window} AND instr(lower(title||' '||name||' '||body),lower(?1))
                   ORDER BY at DESC,id LIMIT 51 OFFSET ?""",
                (q, *bounds, offset),
            ).fetchall()
            items = [dict(r) for r in rows[:50]]
            if request["action"] == "phone_library":
                phone_labels(db, items)
            else:
                for item in items:
                    item.pop("clip_start")
            return dict(response, items=items, more=len(rows) > 50)
        params = list(bounds)
        if mode == 2:
            sql = f"SELECT id,title,at,name AS names,1 AS amount FROM originals WHERE {window}"
            if q:
                sql += " AND instr(lower(title||' '||name||' '||body),lower(?))"
                params.append(q)
        elif bounds:
            # A thread can span many periods. Rank by its last activity inside the
            # window, including when the search hit was an earlier step.
            sql = f"""SELECT t.id AS id,t.title,max(s.at) AS at,
                             replace(group_concat(DISTINCT o.name), ',', ' · ') AS names,
                             count(DISTINCT s.source) AS amount
                      FROM steps s CROSS JOIN stories t ON t.id=s.story
                      JOIN originals o ON o.id=s.source WHERE {window}"""
            if mode == 0:
                sql += " AND mixed=1"
            sql += " GROUP BY t.id"
            if q:
                sql += """ HAVING instr(lower(t.title),lower(?))
                           OR max(instr(lower(o.name||' '||s.body),lower(?)))"""
                params.extend((q, q))
        else:
            sql = "SELECT id,title,at,names,amount FROM stories WHERE " + ("mixed=1" if mode == 0 else "1")
            if q:
                sql += """ AND (instr(lower(title||' '||names),lower(?1)) OR EXISTS
                   (SELECT 1 FROM steps WHERE story=stories.id AND instr(lower(body),lower(?1))))"""
                params.append(q)
        rows = db.execute(sql + " ORDER BY at DESC,id LIMIT 51 OFFSET ?", (*params, offset)).fetchall()
        items = [dict(r) for r in rows[:50]]
        if mode != 2 and items:
            # Titles on this page can collide with threads outside the current filter.
            duplicates = {title for (title,) in db.execute(
                """SELECT title FROM stories WHERE title IN (SELECT value FROM json_each(?))
                   GROUP BY title HAVING count(*) > 1""",
                (json.dumps([item["title"] for item in items]),),
            )}
            candidates = {
                item["id"]: item for item in items
                if item["title"] in duplicates or re.match(r"^\d{4}-\d{2}-\d{2} ", item["title"])
            }
            # Use steps_by_story to stop at the earliest excerpt even in long threads.
            if candidates:
                for key, text in db.execute(
                    f"""SELECT page.value, (SELECT substr(body,1,256) FROM steps s
                       WHERE s.story=page.value AND {window} ORDER BY s.at,s.rowid LIMIT 1)
                       FROM json_each(?) AS page""", (*bounds, json.dumps(list(candidates)))
                ):
                    if not text:
                        continue
                    lead = re.sub(
                        r"^(?:\d{4}-\d{2}-\d{2}[T ][0-9:Z.+-]+\s+)?(?:participant\s+)?",
                        "",
                        caption(text),
                    )
                    title = candidates[key]["title"]
                    if lead and not title.startswith(lead):
                        candidates[key]["title"] = lead[:44] + " · " + title
        return dict(response, items=items, more=len(rows) > 50)
