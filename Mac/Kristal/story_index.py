"""Disposable local read model. Only authorized native TiMem records form links."""

from __future__ import annotations

import json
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
            "timem",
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
        name = "PersonOS"
    stamp = moment(row["at"])
    body = row["text"] or "\n".join(t["at"] + "  " + t["role"] + "  " + t["text"] for t in row["turns"])
    note = ""
    if "details" in row:
        info = row["details"]
        labels = " · ".join(info["labels"])
        note = "本机识别" if info["readable"] else "无法读取画面"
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
        db.executemany("INSERT INTO originals VALUES(?,?,?,?,?,?,?)", map(source, rows))
        index_speakers(db, rows)
        origins = {row["origin"]["library"] + "|" + row["origin"]["item"]: row["external"] for row in rows}
        item_ids = {item: origins[m["library"] + "|" + m["item"]] for item, m in native.items()}
        titles = {
            key: (name, title) for key, name, title in db.execute("SELECT id,name,title FROM originals")
        }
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
          CREATE INDEX stories_by_date ON stories(at DESC,id);
          CREATE INDEX originals_by_date ON originals(at DESC,id);
        """)
        db.commit()
    temp.replace(path)


def question_memories(path, stamp, request, *, formal):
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
        sql = f"SELECT * FROM ({sql}) WHERE kind IN ('thread','goal','matter')"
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
        if key:
            if mode == 2:
                # Split long originals only at display time. Keep every character.
                row = db.execute(
                    "SELECT name,at,title,original,note,body FROM originals WHERE id=?", (key,)
                ).fetchone()
                if not row:
                    return dict(response, steps=[], more=False)
                body = row["body"]
                start = offset * 8000
                return dict(
                    response,
                    steps=[
                        dict(
                            name=row["name"],
                            at=row["at"],
                            title=row["title"],
                            body=body[start : start + 8000],
                            original=row["original"],
                            phase="",
                            note=row["note"],
                            source=key,
                        )
                    ],
                    more=start + 8000 < len(body),
                )
            rows = db.execute(
                """SELECT o.name,s.at,o.title,o.original,o.note,s.phase,s.body,s.source
                FROM steps s JOIN originals o ON o.id=s.source
                WHERE s.story=? ORDER BY s.at,s.rowid LIMIT 41 OFFSET ?""",
                (key, offset),
            ).fetchall()
            return dict(response, steps=[dict(r) for r in rows[:40]], more=len(rows) > 40)

        if mode == 2 and request.get("action") == "phone_originals":
            # Apply current native channel policy before paging, even for older indexes.
            # Media edits and source withdrawals are also checked by stories.dispatch.
            rows = db.execute(
                """SELECT id, title, at, name AS names, 1 AS amount,
                          substr(body, max(1, instr(lower(body),lower(?1))-1200), 8000) AS summary
                   FROM originals
                   WHERE (original IS NULL OR original NOT IN (SELECT value FROM json_each(?2)))
                   AND instr(lower(title||' '||name||' '||body),lower(?1))
                   ORDER BY at DESC,id LIMIT 51 OFFSET ?3""",
                (q, json.dumps(request["excluded"]), offset),
            ).fetchall()
            return dict(response, items=[dict(r) for r in rows[:50]], more=len(rows) > 50)
        if mode == 2 and request.get("action") in ("library", "phone_library"):
            # A single page of bounded excerpts. PersonOS originals and media have
            # their own controls and must not be readable via a second route.
            rows = db.execute(
                """SELECT id, title, at, name AS names, 1 AS amount,
                          max(0, instr(lower(body),lower(?1))-1201) AS clip_start,
                          substr(body, max(1, instr(lower(body),lower(?1))-1200), 8000) AS summary
                   FROM originals WHERE name IN ('Hi', 'REDoc', 'Sayver', '飞书', '知识卡', '课程', '记录')
                   AND instr(lower(title||' '||name||' '||body),lower(?1))
                   ORDER BY at DESC,id LIMIT 51 OFFSET ?2""",
                (q, offset),
            ).fetchall()
            items = [dict(r) for r in rows[:50]]
            if request["action"] == "phone_library":
                phone_labels(db, items)
            else:
                for item in items:
                    item.pop("clip_start")
            return dict(response, items=items, more=len(rows) > 50)
        if mode == 2:
            sql = "SELECT id,title,at,name AS names,1 AS amount FROM originals WHERE 1"
            if q:
                sql += " AND instr(lower(title||' '||name||' '||body),lower(?))"
        else:
            sql = "SELECT id,title,at,names,amount FROM stories WHERE " + ("mixed=1" if mode == 0 else "1")
            if q:
                sql += """ AND (instr(lower(title||' '||names),lower(?1)) OR EXISTS
                   (SELECT 1 FROM steps WHERE story=stories.id AND instr(lower(body),lower(?1))))"""
        params = ([q] if q else []) + [offset]
        rows = db.execute(sql + " ORDER BY at DESC,id LIMIT 51 OFFSET ?", params).fetchall()
        items = [dict(r) for r in rows[:50]]
        if mode != 2:
            # Many distinct threads can cite one long file. Give these rows
            # a distinguishing extract while preserving its original title.
            for item in items:
                title = item["title"]
                duplicate = db.execute(
                    "SELECT 1 FROM stories WHERE title=? AND id<>? LIMIT 1",
                    (title, item["id"]),
                ).fetchone()
                if duplicate or re.match(r"^\d{4}-\d{2}-\d{2} ", title):
                    excerpt = db.execute(
                        "SELECT substr(body,1,256) FROM steps WHERE story=? ORDER BY at,rowid LIMIT 1",
                        (item["id"],),
                    ).fetchone()
                    if excerpt:
                        lead = re.sub(
                            r"^(?:\d{4}-\d{2}-\d{2}[T ][0-9:Z.+-]+\s+)?(?:participant\s+)?",
                            "",
                            caption(excerpt[0]),
                        )
                        if lead and not title.startswith(lead):
                            item["title"] = lead[:44] + " · " + title
        return dict(response, items=items, more=len(rows) > 50)
