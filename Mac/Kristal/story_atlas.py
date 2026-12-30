"""PersonOS read model of verified Kristal memories. Rebuild offline on source changes."""

from __future__ import annotations

import json
import sqlite3
import tempfile
from contextlib import closing

from story_evolution import index_originals
from story_index import read as original_read
from story_index import index_speakers, time_range
from story_sources import digest, readonly

KINDS = [
    "thread",
    "matter",
    "total",
    "goal",
    "person",
    "video",
    "day",
    "mixed",
    "session",
]


def revision(root):
    p = root / "atlas.db"
    if not p.is_file() or p.is_symlink():
        return None
    stats = p.stat()
    v = root / "video.json"
    return digest(
        f"atlas-5/{stats.st_mtime_ns}/{stats.st_size}/{v.stat().st_mtime_ns if v.exists() else 0}"
    )


def clock(t):
    return f"{int(t) // 60:02}:{t % 60:06.3f}"


def video_steps(v):
    old = ""
    for w in v["windows"]:
        a, b = w["start"], w["end"]
        labels = " · ".join("%.2fs" % s for s in w["times"])
        details = [w["description"]]
        for index in w["speech"]:
            s = v["speech"][index]
            details.append(f"{clock(s['start'])}–{clock(s['end'])}  转写  {s['text']}")
        for f in v["frames"]:
            x = " ".join(f["text"].split())
            if not a <= f["time"] < b or not x or x == old:
                continue
            details.append(f"{f['time']:.2f}s  画面文字  {x}")
            old = x
        yield clock(a) + "–" + clock(b), "画面采样  " + labels, "\n".join(details)


def publish(target, folder, stamp, rows):
    with tempfile.TemporaryDirectory(dir=target.parent) as tmp:
        from pathlib import Path

        stage = Path(tmp) / "reading.db"
        with closing(sqlite3.connect(stage)) as db, db:
            db.executescript("""
            create table state(stamp text, stats text);
            create table originals(id text primary key,name text,at real,title text,body text,original text,note text);
            create table stories(id text primary key,kind text,title text,summary text,names text,at real,amount int,mixed int);
            create table steps(story text,at real,phase text,body text,source text,locator text,child text,head text);
            """)
            index_speakers(db, rows)
            metadata = {}
            names = {}
            vids = {}
            stats = {"total": len(rows), "formal": 1}
            for row, orig in index_originals(db, rows):
                m = row["origin"]
                key = (m["library"], m["item"], m["version"])
                if key in metadata:
                    raise ValueError("Ambiguous source")
                metadata[key] = (orig[0], digest(row["text"]))
                names[orig[0]] = orig[1]
                if row["sub"] == "video":
                    vids[m["item"]] = (orig[0], m["version"], orig[2])
            for name, n in db.execute(
                "select name,count(*) from originals group by name"
            ):
                stats["source." + name] = n
            with closing(readonly(folder / "atlas.db")) as native:
                items = {}
                for item, meta in native.execute(
                    "select item_id,metadata from kristal_items where owner_app_id='personos' and visibility='app' and user_id='local' and account_domain='default'"
                ):
                    m = json.loads(meta)
                    orig = metadata.get((m["library"], m["item"], m["version"]))
                    if orig and (not m.get("revision") or orig[1] == m["revision"]):
                        items[item] = orig[0]
                segments = {}
                for sid, item, at, end, title, summary, quote, label in native.execute(
                    """select r.segment_id,l.item_id,r.start_ms,r.end_ms,r.title,r.summary,r.quote,r.phase from timem_review r join kristal_segment_sources l using(segment_id)"""
                ):
                    if item in items:
                        segments[sid] = (
                            items[item],
                            at / 1000,
                            end / 1000,
                            title,
                            summary,
                            quote,
                            label,
                        )
                stats.update(segments=len(segments), native=len(set(items.values())))
                used = set()
                cards = {}
                for (
                    unit,
                    level,
                    at,
                    raw,
                ) in native.execute("""select unit,level,end_ms,data from kristal_memories where level!='segment'
                    and user_id='local' and account_domain='default' and memory_type='timem'"""):
                    info = json.loads(raw)
                    ids = info["hits"][0]["segments"]
                    if not ids or any(i not in segments for i in ids):
                        continue
                    a = info["interpretation"]
                    cards[unit] = (level, a, ids, at / 1000)
                for unit, (kind, a, ids, at) in cards.items():
                    targets = {segments[s][0] for s in ids}
                    steps = a.get("steps", [])
                    if not all(t in cards for t in steps):
                        continue
                    main = ids
                    if kind == "thread":
                        main = [s for t in steps for s in cards[t][1]["focus"]]
                    if kind == "matter":
                        main = a["focus"]
                    if kind == "goal":
                        main = [s for t in steps for s in cards[t][1]["focus"]]
                    live = {names[segments[s][0]] for s in main}
                    libs = {names[k] for k in targets}
                    label = " · ".join(sorted(libs))
                    if kind == "person":
                        label = a["relation"]
                    day = a.get("title", "")
                    if kind == "day":
                        day = unit[4:] + "  " + day
                    body = a["summary"]
                    if kind == "goal":
                        body = (
                            "本人明确表达过的目标，完成情况需结合后续证据核对。\n"
                            + body
                        )
                    if kind == "thread":
                        used.update(targets)
                        body += f"\n{len(steps)} 件事 · {len(live)} 种活动来源"
                    if kind in ("matter", "thread", "goal"):
                        at = max(segments[s][2] for s in main)
                    db.execute(
                        "insert into stories values(?,?,?,?,?,?,?,?)",
                        (
                            unit,
                            kind,
                            day,
                            body,
                            label,
                            at,
                            len(targets),
                            int(len(live) > 1),
                        ),
                    )

                    def add(s, body, head, note="", phase="", child=None, when=None):
                        key, t = segments[s][:2]
                        db.execute(
                            "insert into steps values(?,?,?,?,?,?,?,?)",
                            (
                                unit,
                                t if when is None else when,
                                phase,
                                body,
                                key,
                                note,
                                child,
                                head,
                            ),
                        )

                    if kind == "thread":
                        for t in steps:
                            c = cards[t][1]
                            focus = c["focus"]
                            step_names = " · ".join(
                                sorted({names[segments[s][0]] for s in focus})
                            )
                            add(
                                focus[0],
                                c["summary"],
                                c["title"],
                                step_names + " · " + str(len(c["refs"])) + " 段证据",
                                child=t,
                                when=max(segments[s][2] for s in focus),
                            )
                    elif kind == "goal":
                        for x in a["claims"]:
                            s = x["sid"]
                            add(
                                s,
                                "“" + x["quote"] + "”",
                                cards[x["child"]][1]["title"],
                                "本人原话 · " + names[segments[s][0]],
                                child=x["child"],
                            )
                    elif kind == "person":
                        for s in ids:
                            x = a["mentions"][s]
                            quote = x["quote"]
                            body = (
                                x["role"] + "\n" + segments[s][4]
                                if x["role"]
                                else "“" + quote + "”\n" + segments[s][4]
                            )
                            add(s, body, segments[s][3], a["relation"])
                    else:
                        for s in ids:
                            _, _, _, title, summary, excerpt, phase = segments[s]
                            bg = a.get("background", {}).get(s)
                            add(
                                s,
                                summary + "\n“" + excerpt + "”",
                                title,
                                bg or "",
                                phase="reference" if bg else phase,
                            )
                stats["linkedSources"] = len(used)
            video_path = folder / "video.json"
            if video_path.is_file():
                videos = json.loads(video_path.read_bytes())
                for vid, v in videos.items():
                    if vid not in vids or vids[vid][1] != v["sha"]:
                        continue
                    key, _, at = vids[vid]
                    steps = list(video_steps(v))
                    if not steps:
                        continue
                    title = v["windows"][0]["description"]
                    amount = len(v["frames"])
                    label = f"{clock(v['duration'])} · {amount} 帧 · {len(v['speech'])} 段语音"
                    unit = "video:" + key
                    overall = (
                        "本机视觉模型解读 · 转写与画面文字可能有误。按原片时间核对。"
                    )
                    if v["clock"] == "file_created":
                        label += " · 文件时间"
                        overall += " 日期取自文件创建时间，拍摄日期未确认。"
                    if not v["audio"]:
                        overall += " 原片没有音轨。"
                    elif not v["speech"]:
                        overall += " 未识别出可转写的语音。"
                    db.execute(
                        "insert into stories values(?,?,?,?,?,?,?,?)",
                        (unit, "video", title, overall, label, at, 1, 0),
                    )
                    full = []
                    for head, note, body in steps:
                        db.execute(
                            "insert into steps values(?,?,?,?,?,?,?,?)",
                            (unit, at, "video", body, key, note, None, head),
                        )
                        full.append(head + "\n" + body)
                    db.execute(
                        "update originals set body=body||?,title=?,note=? where id=?",
                        ("\n\n" + "\n\n".join(full), title, label, key),
                    )
                    for metric, n in [
                        ("frames", amount),
                        ("speech", len(v["speech"])),
                        ("scenes", len(steps)),
                    ]:
                        stats[metric] = stats.get(metric, 0) + n
            stats.update(
                dict(db.execute("select kind,count(*) from stories group by 1"))
            )
            stats["mixed"] = db.execute(
                "select count(*) from stories where kind='thread' and mixed=1"
            ).fetchone()[0]
            stats["stories"] = stats.get("thread", 0)
            db.execute("insert into state values(?,?)", (stamp, json.dumps(stats)))
            db.executescript("""
                create index by_story on steps(story,at);
                create index by_child on steps(child,at,story) where child is not null;
                create index by_step_date on steps(at,story);
                create index by_date on stories(kind,at desc,id);
                create index originals_by_date on originals(at desc,id);
            """)
            if db.execute(
                "select 1 from steps s left join originals o on o.id=s.source where o.id is null limit 1"
            ).fetchone():
                raise ValueError("Unresolved original")
            db.commit()
        stage.replace(target)
        return stats


# A whole-story summary can describe events outside the selected dates.
_WINDOW_FIELDS = """
    max(p.at) as at, replace(group_concat(distinct o.name), ',', ' · ') as names,
    count(distinct p.source) as amount, null as summary
"""


def _linked(db, key, window, bounds):
    """Only a shared matter inside both timelines can link a thread and a goal."""
    fields = _WINDOW_FIELDS if bounds else "s.at as at,s.names,s.amount,s.summary"
    originals = "join originals o on o.id=p.source" if bounds else ""
    rows = db.execute(f"""
        select s.id,s.title,{fields},s.kind
        from steps p join stories s on s.id=p.story
        join stories anchor on anchor.id=?1 {originals}
        where {window} and p.child in (
            select p.child from steps p where p.story=?1 and {window} and trim(p.child)!=''
        ) and anchor.kind = case s.kind when 'goal' then 'thread' when 'thread' then 'goal' end
        group by s.id order by at desc,s.id limit 6
    """, [key, *bounds, *bounds])
    return [dict(row) for row in rows]


def _window_stories(db, kind, query, off, window, bounds, limit):
    # Start with the date index so zooming into a day does not touch every story.
    sql = f"""
        select s.id,s.title,{_WINDOW_FIELDS}
        from steps p cross join stories s on s.id=p.story
        join originals o on o.id=p.source
        where {window} and s.kind=?
    """
    args = [*bounds, "thread" if kind == "mixed" else kind]
    if kind == "mixed":
        sql += " and s.mixed=1"
    sql += " group by s.id"
    if query:
        # A match selects the story, without discarding its other in-window steps.
        sql += """ having instr(lower(s.title),lower(?))
                   or max(instr(lower(coalesce(p.head,'')||' '||p.body),lower(?)))"""
        args.extend([query, query])
    sql += " order by at desc,s.id limit ? offset ?"
    return db.execute(sql, args + [limit + 1, off]).fetchall()


def read(path, stamp, request, *, limit=50, local=None):
    if not path.is_file() or path.is_symlink():
        return None
    mode = request.get("mode", 0)
    if mode == 2:
        return original_read(path, stamp, request)
    if mode == 4:
        from attribution_review import person_index
        reader = person_index(path, stamp, local)
    else:
        reader = readonly(path)
    with closing(reader) as db:
        db.row_factory = sqlite3.Row
        current, raw = db.execute("select stamp,stats from state").fetchone()
        if current != stamp:
            return None
        reply = dict(status="ready", stamp=stamp, stats=json.loads(raw))
        if request.get("action") in ("status", "sync"):
            return reply
        kind = KINDS[mode]
        off = max(int(request.get("offset", 0)), 0)
        window, bounds = time_range("p.at", request.get("start"), request.get("end"))
        key = request.get("id")
        if kind == "person" and key and local is not None:
            if redirect := db.execute("select target from redirects where id=?", (key,)).fetchone():
                key = redirect[0]
        if kind == "person" and key and request.get("action") == "saved_story":
            rows = db.execute("select id,title,names,at,amount,kind,summary from stories where id=? and kind='person'",
                              (key,)).fetchall()
            excluded = set(request.get("excluded") or [])
            return dict(reply, items=[dict(r) for r in rows if not excluded.intersection(r["names"].split(" · "))
                                      and not (r["names"] == "直接对话" and "Hi" in excluded)])
        if key:
            columns = {row["name"] for row in db.execute("pragma table_info(steps)")}
            if not {"child", "head"} <= columns:
                return original_read(path, stamp, request)
            order = "p.at desc,p.rowid desc" if request.get("newest") is True else "p.at,p.rowid"
            rows = db.execute(
                f"""select o.name,p.at,o.title,o.original,p.locator as note,p.phase,p.body,p.source,p.child,p.head
                    from steps p join originals o on o.id=p.source
                    where p.story=? and {window} order by {order} limit 41 offset ?""",
                [key, *bounds, off],
            ).fetchall()
            if off == 0 and request.get("action") == "detail" and kind in ("thread", "mixed", "goal"):
                reply["linked"] = _linked(db, key, window, bounds)
            return dict(reply, steps=[dict(x) for x in rows[:40]], more=len(rows) > 40)
        query = request.get("query", "").strip()
        if bounds:
            rows = _window_stories(db, kind, query, off, window, bounds, limit)
            return dict(reply, items=[dict(x) for x in rows[:limit]], more=len(rows) > limit)
        sql = "select id,title,names,at,amount,summary from stories where kind=?"
        args = ["thread" if mode == 7 else kind]
        if mode == 7:
            sql += " and mixed=1"
        if query:
            sql += """ and (instr(lower(title||' '||summary||' '||names),lower(?)) or exists (select 1 from steps where story=stories.id and instr(lower(head||' '||body),lower(?))))"""
            args.extend([query, query])
        sql += (
            " order by "
            + (
                "mixed desc,"
                if mode == 0
                else "names='直接对话' desc,"
                if mode == 4
                else ""
            )
            + "at desc,id limit ? offset ?"
        )
        rows = db.execute(sql, args + [limit + 1, off]).fetchall()
        return dict(reply, items=[dict(x) for x in rows[:limit]], more=len(rows) > limit)
