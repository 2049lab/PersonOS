"""Publish only fully bound records. The formal segment database is immutable."""

from __future__ import annotations

import collections
import json
import sqlite3
import tempfile
from contextlib import closing
from pathlib import Path

from memory_actors import reviewed_people
from memory_attribution import load
from memory_scope import folder, readonly, support


def output(rows, *, read=None):
    if read is None:
        from memory_layers import read

    events = read("matters")
    people = reviewed_people(read("people"), load(support).get("people", {}))
    goals = read("intentions")
    threads = read("narratives")
    context = read("context")
    bridges = read("crossings")
    remap = {}
    for new, v in bridges.items():
        extra = {}
        for old in v["members"]:
            if old in remap:
                raise ValueError("Duplicate crossover")
            remap[old] = new
            del events[old]
            extra.update(context.get(old, {}))
        context[new] = extra
        events[new] = v
    for t in [*threads.values(), *goals.values()]:
        t["members"] = list(dict.fromkeys(remap.get(k, k) for k in t["members"]))

    def ordered(refs):
        return sorted(
            set(refs), key=lambda s: (rows[s]["end_ms"], rows[s]["start_ms"], s)
        )

    def summary(kind, k, title, body, refs, **meta):
        if not refs or not title or not body:
            raise ValueError("Unbound card")
        return dict(
            unit=kind + ":" + k[:44],
            kind=kind,
            title=title,
            summary=body,
            refs=ordered(refs),
            **meta,
        )

    timeline = {}
    for key, e in events.items():
        more = context.get(key, {})
        refs = ordered(e["refs"] + list(more))
        timeline[key] = summary(
            "matter",
            key,
            e["title"],
            e["summary"],
            refs,
            background=more,
            focus=e["refs"],
        )
        yield timeline[key]
    for k, t in threads.items():
        steps = sorted(
            set(t["members"]), key=lambda x: rows[events[x]["refs"][-1]]["end_ms"]
        )
        if len({events[x]["day"] for x in steps}) < 2:
            continue
        refs = ordered(s for x in steps for s in timeline[x]["refs"])
        yield summary(
            "thread",
            k,
            t["title"],
            t["summary"],
            refs,
            steps=[timeline[x]["unit"] for x in steps],
        )
    for k, g in goals.items():
        claims = sorted(g["claims"], key=lambda c: rows[c["sid"]]["end_ms"])
        for c in claims:
            if c["quote"] not in rows[c["sid"]]["text"] or not any(
                c["quote"] in x for x in rows[c["sid"]]["me"]
            ):
                raise ValueError("Unattributed goal")
        refs = ordered(s for x in g["members"] for s in timeline[x]["refs"])
        body = g["summary"]
        yield summary(
            "goal",
            k,
            g["title"],
            body,
            refs,
            claims=[
                dict(
                    sid=c["sid"],
                    quote=c["quote"],
                    child=timeline[remap.get(c["eid"], c["eid"])]["unit"],
                )
                for c in claims
            ],
            steps=[timeline[x]["unit"] for x in g["members"]],
        )
    titles = collections.Counter(p["title"].casefold() for p in people.values())
    for k, p in people.items():
        refs = ordered(p["links"])
        dates = {rows[x]["day"] for x in refs}
        detail = (
            p["relation"]
            + " · "
            + str(len(dates))
            + " 天 · "
            + str(len(refs))
            + " 个片段"
        )
        direct = p["relation"] == "直接对话"
        if not direct:
            detail += "。仅记录原文称呼，身份和参与情况待核实。"
        elif p.get("corrected"):
            detail += " · 本人已校正"
        if titles[p["title"].casefold()] > 1:
            detail += " · " + rows[refs[0]]["lib"] + " · " + k[:8]
        links, aliases = {}, {}
        for sid in refs:
            link = p["links"][sid]
            quote = link["quote"]
            if not quote or quote not in rows[sid]["text"]:
                raise ValueError("Invalid participant")
            entry = dict(quote=quote, role="" if direct else "仅提及「" + quote + "」，参与情况待核实")
            if direct:
                account = link["account"]
                entry.update(account=account, source=rows[sid]["lib"], aliases=sorted(link["aliases"]))
                for name, at in link["aliases"].items():
                    key = (account, name)
                    if key not in aliases or at > aliases[key]["at"]:
                        aliases[key] = dict(name=name, source=entry["source"], account=account,
                                            at=at, sid=sid)
            links[sid] = entry
        if aliases:
            accounts = {account for account, _ in aliases}
            if len(accounts) > 1:
                detail += " · " + str(len(accounts)) + " 个账号"
                for account in sorted(accounts):
                    labels = sorted(name for key, name in aliases if key == account)
                    source = aliases[account, labels[0]]["source"]
                    detail += "\n" + source + " · " + account[:8] + " · " + "、".join(labels)
            else:
                labels = sorted(name for _, name in aliases if name != p["title"])
                if labels:
                    detail += " · 来源称呼 " + "、".join(labels)
        yield summary(
            "person",
            k,
            p["title"],
            detail,
            refs,
            mentions=links,
            aliases=list(aliases.values()),
            corrected=p.get("corrected", False),
            relation=p["relation"],
        )


def native(build, rows, cards, path):
    from kristal.application.container import sql_repos
    from kristal.infrastructure.clients.sqlite import SQLite
    from memory_layers import encode
    from memory_publish import init, write_native

    base = folder / "kristal.db"
    db = SQLite(path=str(base))
    try:
        sources = {
            s.segment_id: s
            for s in sql_repos(db).segments.query_user(
                "default", "local", owner_app_ids=["personos"], light=False
            )
            if s.segment_id in rows
        }
    finally:
        db.close()
    if set(sources) != set(rows):
        raise ValueError("Missing segments")
    answers = {}
    with closing(readonly(base)) as db:
        rollups = []
        for unit, level, raw in db.execute(
            "select unit,level,data from kristal_memories"
        ):
            data = json.loads(raw)
            ids = data["hits"][0]["segments"]
            if any(s not in sources for s in ids):
                continue
            if level == "segment":
                answers[ids[0]] = data["interpretation"]
            elif level in ("session", "day"):
                rollups.append(
                    (unit, level, [sources[s] for s in ids], data["interpretation"])
                )
    for card in cards:
        ids = card["refs"]
        a = dict(
            card,
            memory=card.get("relation", ""),
            evidence=ids,
            model=build.model.model.version
            if card["kind"] != "person"
            else "source-attribution",
            policy="grounded-1",
        )
        rollups.append((card["unit"], card["kind"], [sources[s] for s in ids], a))
    print("binding", len(sources), len(rollups))
    init(folder / "inputs.db", path, list(sources.values()))
    write_native(build, path, list(sources.values()), answers, {}, derived=rollups)
    with closing(sqlite3.connect(path, uri=True)) as db, db:
        db.execute("attach database ? as original", (base.as_uri() + "?mode=ro",))
        db.execute(
            "insert into timem_provenance select p.* from original.timem_provenance p join main.kristal_segments s using(segment_id)"
        )
        counts = dict(
            db.execute(
                "select level,count(*) from main.kristal_memories group by level"
            )
        )
        print("native", counts)
        db.execute("insert into timem_build values(?)", (encode(counts),))
        if sum(counts.values()) != len(rows) + len(rollups):
            raise ValueError("Count mismatch")
        if db.execute("""select 1 from main.kristal_memory_sources l left join main.kristal_segments s using(segment_id)
           left join main.kristal_memories m using(memory_id) where s.segment_id is null or m.memory_id is null
           or s.end_ms>m.end_ms or s.start_ms<m.start_ms limit 1""").fetchone():
            raise ValueError("Dangling evidence")
        if db.execute("pragma main.quick_check").fetchone()[0] != "ok":
            raise ValueError("Database check")
        db.commit()
        db.execute("pragma main.wal_checkpoint(truncate)")
        db.execute("pragma main.journal_mode=delete")


def publish():
    from memory_layers import start

    build, rows, views = start()
    cards = list(output(rows))
    print("cards", collections.Counter(c["kind"] for c in cards))
    with tempfile.TemporaryDirectory(dir=folder) as tmp:
        path = Path(tmp) / "atlas.db"
        native(build, rows, cards, path)
        path.replace(folder / "atlas.db")
