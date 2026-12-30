"""Produce grounded higher memories through Kristal's registered TiMem model."""

from __future__ import annotations

import collections
import hashlib
import json
import os
import sqlite3
from datetime import datetime

from memory_build import encode, safe
from memory_production import open_build
from memory_scope import folder, readonly
from timem import consolidation as tc


def digest(x):
    return hashlib.sha256(encode(x).encode()).hexdigest()


def time_at(ms):
    return datetime.fromtimestamp(ms / 1000)


def clipped(s, n):
    return s if len(s) <= n else s[: n // 2] + " … " + s[-n // 2 :]


def catalog():
    snap = json.loads((folder / "scope.json").read_bytes())
    allowed = set(snap["items"])
    db = readonly(folder / "kristal.db")
    db.row_factory = sqlite3.Row
    rows = {}
    for r in db.execute("""select t.*,s.subtype,s.entries,i.item_id,i.metadata from timem_review t
       join kristal_segments s using(segment_id) join kristal_segment_sources l using(segment_id)
       join kristal_items i using(item_id) where s.superseded=0 and s.user_id='local' and s.account_domain='default'
       order by t.end_ms,t.start_ms,t.seq,t.segment_id"""):
        if r["item_id"] not in allowed:
            continue
        a = dict(r)
        meta = json.loads(a.pop("metadata"))
        lib = "ChatGPT" if a["subtype"] == "agent.session" else meta["library"]
        a.update(
            lib=lib,
            original=meta.get("original"),
            meta=meta,
            day=time_at(r["end_ms"]).date().isoformat(),
        )
        a["interactive"] = (
            a["subtype"] in ("agent.session", "note", "transcript.ambient")
            or lib == "Hi"
        )
        a["me"] = [
            b["text"]
            for e in json.loads(a.pop("entries"))
            if e.get("role") == "user"
            for b in e["content"]
            if b.get("text")
        ]
        rows[a["segment_id"]] = a
    views = {}
    for r in db.execute(
        "select memory_id,level,end_ms,data from kristal_memories where level in ('session','day')"
    ):
        a = json.loads(r["data"])
        ids = a["hits"][0]["segments"]
        if not set(ids) <= rows.keys():
            continue
        x = a["interpretation"]
        views[r["memory_id"]] = dict(
            kind=r["level"],
            title=x["title"],
            summary=x["summary"],
            refs=ids,
            body=x["memory"],
            day=time_at(r["end_ms"]).date().isoformat(),
        )
    db.close()
    return rows, views


def run(build, stage, requests, fn, workers=20, attempts=4):
    result = {}
    cached = {
        k: (fp, json.loads(a))
        for k, fp, a in build.store.execute(
            "select id,hash,answer from results where stage=?", (stage,)
        )
    }
    todo = []
    for k, policy, payload in requests:
        fp = digest([build.model.model.version, policy, payload])
        if k in cached and cached[k][0] == fp:
            result[k] = cached[k][1]
        else:
            todo.append([(k, fp, stage, payload)])

    def generate(batch):
        ((k, _, _, payload),) = batch
        return {k: fn(*payload)}

    for _ in range(attempts):
        if not todo:
            break
        print(stage, "cached", len(result), "todo", len(todo))
        build.run(stage, todo, generate, workers)
        cached = {
            k: (fp, json.loads(a))
            for k, fp, a in build.store.execute(
                "select id,hash,answer from results where stage=?", (stage,)
            )
        }
        pending = []
        for batch in todo:
            ((k, fp, _, _),) = batch
            if k in cached and cached[k][0] == fp:
                result[k] = cached[k][1]
            else:
                pending.append(batch)
        todo = pending
        if (folder / (stage + ".pause")).exists():
            break
    if todo:
        raise RuntimeError("Incomplete " + stage + ": " + str(len(todo)))
    return result


def windows(rows, views):
    days = collections.defaultdict(list)
    for sid, r in rows.items():
        if r["interactive"]:
            days[r["day"]].append(sid)
    overview = {
        v["day"]: safe(v["summary"]) for v in views.values() if v["kind"] == "day"
    }
    sessions = {
        s: safe(v["title"])
        for v in views.values()
        if v["kind"] == "session"
        for s in v["refs"]
    }
    for day, ids in days.items():
        parts = []
        refs = []
        n = 0
        for sid in ids:
            r = rows[sid]
            own = [safe(x) for x in r["me"]]
            item = dict(
                time=time_at(r["end_ms"]).strftime("%H:%M"),
                source=r["lib"],
                title=safe(r["title"]),
                summary=safe(r["summary"]),
                memory=safe(r["memory"]),
                quote=safe(r["quote"]),
            )
            if own:
                item["me"] = [x if len(x) <= 1100 else x[:660] for x in own]
                item["me"] += [x[-420:] for x in own if len(x) > 1100]
            if sid in sessions:
                item["session"] = sessions[sid]
            size = len(encode(item))
            if parts and (len(parts) >= 38 or size + n > 13500):
                yield refs, (parts, overview.get(day, ""))
                parts, refs, n = [], [], 0
            parts.append(item)
            refs.append(sid)
            n += size
        if parts:
            yield refs, (parts, overview.get(day, ""))


def episodes(build, rows, views):
    groups = {}
    failures = {
        r[0]
        for r in build.store.execute(
            "select id from errors where stage='episode' and err='ValueError' group by id having count(*)>=3 except select id from results where stage='episode'"
        )
    }

    def include(ids, p):
        if digest(ids) not in failures:
            groups[digest(ids)] = (ids, p)
        elif len(ids) > 1:
            size = len(ids) // 2
            for part in (slice(0, size), slice(size, None)):
                include(ids[part], (p[0][part], p[1]))
        else:
            groups[digest([ids, "single"])] = (ids, (p[0], ""))

    for ids, p in windows(rows, views):
        include(ids, p)
    answers = run(
        build,
        "episode",
        [(k, tc.EPISODES, p) for k, (_, p) in groups.items()],
        build.model.episodes,
    )
    events = {}
    for k, (ids, p) in groups.items():
        for e in answers[k]:
            e["refs"] = [ids[i] for i in e["refs"]]
            for field, text in [("people", "name"), ("goals", "quote")]:
                values = []
                for a in e[field]:
                    sid = ids[a.pop("i")]
                    if a[text] not in rows[sid]["text"]:
                        continue
                    if field == "goals" and not any(
                        a[text] in x for x in rows[sid]["me"]
                    ):
                        continue
                    values.append(dict(a, sid=sid))
                e[field] = values
            e["day"] = rows[e["refs"][-1]]["day"]
            events[digest([e["refs"], e["title"]])] = e
    print(
        "events",
        len(events),
        "goals",
        sum(len(e["goals"]) for e in events.values()),
        "people",
        sum(len(e["people"]) for e in events.values()),
    )
    return events


def start():
    os.umask(0o077)
    build = open_build(folder)
    rows, views = catalog()
    print(
        "available",
        len(rows),
        len(views),
        "interactive",
        sum(r["interactive"] for r in rows.values()),
    )
    return build, rows, views


def reviewed(build, events, rows):
    from memory_actors import identities, participants

    known = participants(rows)
    candidates = {}
    for eid, e in events.items():
        rs = [rows[s] for s in e["refs"]]
        if not any(r["me"] or r.get("direct") or r["lib"] != "Hi" for r in rs):
            continue
        own = " / ".join(x for r in rs for x in r["me"])
        candidates[eid] = dict(
            day=e["day"],
            title=e["title"],
            summary=e["summary"],
            source=sorted({r["lib"] for r in rs}),
            direct=any(r.get("direct", False) for r in rs),
            me=clipped(safe(own), 330),
            goals=[dict(title=g["title"], quote=g["quote"]) for g in e["goals"]],
        )
    ids = list(candidates)
    groups = [ids[i : i + 28] for i in range(0, len(ids), 28)]
    print("candidates", len(ids))
    input_data = [(digest(g), tc.REVIEW, ([candidates[k] for k in g],)) for g in groups]
    decisions = run(build, "review_events", input_data, build.model.screen)
    accepted = {}
    for g in groups:
        decision = decisions[digest(g)]
        for i in decision["keep"]:
            eid = g[i]
            e = events[eid]
            accepted[eid] = dict(
                e,
                goals=[
                    a for j, a in enumerate(e["goals"])
                    if [i, j] in decision["goals"]
                    and any(a["quote"] in text for text in rows[a["sid"]]["me"])
                ],
            )
    persons = identities(rows, accepted, known)
    print(
        "screened",
        len(accepted),
        "goals",
        sum(len(e["goals"]) for e in accepted.values()),
        "people",
        len(persons),
    )
    return accepted, persons


def features(text):
    import re

    for token in re.findall(
        r"[a-zA-Z][a-zA-Z0-9._-]{1,}|[\u3400-\u9fff]+", text.casefold()
    ):
        if token.isascii():
            yield token
        else:
            for n in (2, 3, 4):
                for i in range(len(token) - n + 1):
                    yield token[i : i + n]


class Nearby:
    def __init__(self, docs):
        self.idx = collections.defaultdict(list)
        self.byid = {}
        for k, (title, detail) in docs.items():
            row = {t: 1 for t in features(detail)}
            row.update({t: 3 for t in features(title)})
            self.byid[k] = row
            for t in row:
                self.idx[t].append(k)

    def rank(self, query, allowed=None):
        import math

        scores = collections.Counter()
        n = len(self.byid)
        for token, w in query.items():
            index = self.idx.get(token)
            if not index or len(index) > max(16, n * 0.10):
                continue
            weight = math.log(1 + n / len(index)) * w
            for k in index:
                if allowed is None or k in allowed:
                    scores[k] += weight * self.byid[k][token]
        for k in scores:
            scores[k] /= math.sqrt(12 + len(self.byid[k]))
        return scores


def packs(units):
    docs = {
        k: (e["title"] + " " + e.get("anchor", ""), e["summary"])
        for k, e in units.items()
    }
    search = Nearby(docs)
    left = set(units)
    for seed in sorted(
        left, key=lambda k: (-len(units[k]["members"]), units[k]["day"], k)
    ):
        if seed not in left:
            continue
        left.remove(seed)
        cluster = [seed]
        scores = search.rank(search.byid[seed], left)
        for k, v in scores.most_common(40):
            if v < 2.4:
                break
            left.remove(k)
            cluster.append(k)
        if len(cluster) > 1:
            yield sorted(cluster, key=lambda k: (units[k]["day"], k))


def organize(build, units, kind):
    for step in range(3):
        groups = list(packs(units))
        instructions = tc.GOALS if kind == "goal" else tc.LINKS
        jobs = []
        for g in groups:
            items = [
                {
                    k: v
                    for k, v in units[x].items()
                    if k in {"day", "title", "summary", "anchor", "start"}
                }
                for x in g
            ]
            jobs.append((digest(g), instructions, (kind, items)))
        answers = run(build, kind + str(step), jobs, build.model.organize)
        combined = {}
        seen = set()
        for g in groups:
            for answer in answers[digest(g)]:
                subset = [g[j] for j in answer["ids"]]
                members = [k for x in subset for k in units[x]["members"]]
                if seen.intersection(subset) or len(members) != len(set(members)):
                    raise ValueError("Overlapping groups")
                seen.update(subset)
                combined[digest(sorted(members))] = dict(
                    members=members,
                    title=answer["title"],
                    summary=answer["summary"],
                    start=min(units[x].get("start", units[x]["day"]) for x in subset),
                    day=max(units[x]["day"] for x in subset),
                )
        print(
            "organize",
            kind,
            step,
            len(units),
            "combined",
            len(combined),
            "from",
            len(seen),
        )
        if not seen:
            break
        units = {k: e for k, e in units.items() if k not in seen}
        units.update(combined)
    return units


def structures(build, events):
    flat = {}
    for k, e in events.items():
        for g in e["goals"]:
            flat[digest([g["sid"], g["quote"]])] = dict(g, eid=k, day=e["day"])
    goals = organize(
        build,
        {
            k: dict(title=g["title"], summary=g["quote"], day=g["day"], members=[k])
            for k, g in flat.items()
        },
        "goal",
    )
    for g in goals.values():
        g["claims"] = [flat[k] for k in g.pop("members")]
        g["members"] = list(dict.fromkeys(a["eid"] for a in g["claims"]))
    save("goals", goals)
    tasks = organize(
        build,
        {
            k: dict(
                title=e["title"],
                summary=e["summary"],
                anchor=e["anchor"],
                day=e["day"],
                members=[k],
            )
            for k, e in events.items()
        },
        "thread",
    )
    threads = {
        k: e
        for k, e in tasks.items()
        if len({events[x]["day"] for x in e["members"]}) >= 2
    }
    save("tracks", threads)
    print("multi-day threads", len(threads), "goals", len(goals))
    return threads, goals


def save(name, data):
    temp = folder / (name + ".part")
    temp.write_text(encode(data))
    temp.replace(folder / (name + ".json"))


def read(name):
    return json.loads((folder / (name + ".json")).read_bytes())


def enrich(build, events, rows):
    # A document can contextualize an event, never establish participation.
    docs = {
        sid: (r["title"], r["summary"] + " " + r["memory"])
        for sid, r in rows.items()
        if not r["interactive"] and r["phase"] != "unknown"
    }
    search = Nearby(docs)
    grouped = []
    print("reference inventory", len(docs))
    for k, e in events.items():
        important = set(features(e.get("anchor", "") + " " + e["title"]))
        query = {t: 1 for t in features(e["summary"])}
        query.update({t: 3 for t in important})
        candidates = []
        originals = set()
        for sid, score in search.rank(query).most_common():
            if score < 9:
                break
            overlap = set(search.byid[sid]) & query.keys()
            if (
                not any(len(x) >= 3 and len(search.idx[x]) < 200 for x in overlap)
                and len(overlap) < 6
            ):
                continue
            if len(overlap) < 3 or not important.intersection(overlap):
                continue
            r = rows[sid]
            key = r["meta"]["item"]
            if key in originals:
                continue
            originals.add(key)
            candidates.append(sid)
            if len(candidates) >= 5:
                break
        if candidates:
            grouped.append((k, candidates))
    packs = [grouped[i : i + 10] for i in range(0, len(grouped), 10)]

    def payload(pack):
        result = []
        for eid, ids in pack:
            e = events[eid]
            candidates = [
                dict(
                    source=rows[s]["lib"],
                    day=rows[s]["day"],
                    title=safe(rows[s]["title"]),
                    summary=safe(rows[s]["summary"]),
                )
                for s in ids
            ]
            result.append(
                dict(
                    day=e["day"],
                    title=e["title"],
                    summary=e["summary"],
                    candidates=candidates,
                )
            )
        return result

    answers = run(
        build,
        "associate",
        [(digest(g), tc.ASSOCIATE, (payload(g),)) for g in packs],
        build.model.associate,
        workers=12,
    )
    links = collections.defaultdict(dict)
    for g in packs:
        for link in answers[digest(g)]:
            eid, ids = g[link["i"]]
            links[eid][ids[link["j"]]] = link["reason"]
    print("supported", len(links), "links", sum(map(len, links.values())))
    save("context", links)
    return links


def confirm(build, goals):
    keys = list(goals)
    packs = [keys[i : i + 16] for i in range(0, len(keys), 16)]

    def payload(g):
        return [
            dict(
                title=goals[k]["title"], quotes=[c["quote"] for c in goals[k]["claims"]]
            )
            for k in g
        ]

    answers = run(
        build,
        "intention",
        [(digest(g), tc.INTENT, (payload(g),)) for g in packs],
        build.model.intentions,
        workers=8,
    )
    ok = {}
    for g in packs:
        for a in answers[digest(g)]:
            k = g[a["i"]]
            claims = [goals[k]["claims"][j] for j in a["keep"]]
            ok[k] = dict(
                title=a["title"],
                summary=a["summary"],
                claims=claims,
                members=list(dict.fromkeys(c["eid"] for c in claims)),
            )
    save("intentions", ok)
    print("confirmed", len(ok), sum(len(g["claims"]) for g in ok.values()))
    return ok


def synchronize(build, events, rows):
    from datetime import date

    days = collections.defaultdict(list)
    for eid, e in events.items():
        days[date.fromisoformat(e["day"]).toordinal()].append(eid)
    groups = []
    for day in sorted(days):
        near = days[day - 1] + days[day] + days[day + 1]
        if len({rows[s]["lib"] for k in near for s in events[k]["refs"]}) < 2:
            continue
        groups.extend(
            near[i : i + 60] for i in range(0, len(near), 48) if len(near) - i > 1
        )

    def prepare(k):
        e = events[k]
        return dict(
            title=e["title"],
            day=e["day"],
            summary=e["summary"],
            source=" ".join(sorted({rows[s]["lib"] for s in e["refs"]})),
        )

    packs = {digest(g): g for g in groups if len({prepare(k)["source"] for k in g}) > 1}
    decisions = run(
        build,
        "synchronize",
        [(k, tc.CROSS, ("cross", [[prepare(x) for x in g]])) for k, g in packs.items()],
        build.model.reconcile,
        workers=9,
    )
    proposals = {}
    for k, g in packs.items():
        for a in decisions[k]:
            ids = [g[i] for i in a["ids"]]
            refs = sorted(
                {s for x in ids for s in events[x]["refs"]},
                key=lambda s: (rows[s]["end_ms"], s),
            )
            if len({rows[s]["lib"] for s in refs}) < 2:
                continue
            if (
                max(rows[s]["end_ms"] for s in refs)
                - min(rows[s]["end_ms"] for s in refs)
                > 2 * 86400000
            ):
                continue
            proposals[digest(sorted(ids))] = dict(
                title=a["title"],
                summary=a["summary"],
                members=ids,
                day=rows[refs[-1]]["day"],
                refs=refs,
            )
    alias = {}
    for k, e in sorted(
        proposals.items(), key=lambda a: len(a[1]["members"]), reverse=True
    ):
        if not set(e["members"]).intersection(alias):
            alias.update({x: k for x in e["members"]})
    merged = {k: proposals[k] for k in proposals if k in alias.values()}
    save("crossings", merged)
    print("synchronized", len(merged), "from", len(alias))
    return merged


def narrate(build, tracks, events):
    packs = []
    pack = []
    n = 0
    for k, t in tracks.items():
        ids = sorted(t["members"], key=lambda x: events[x]["day"])
        if pack and (len(ids) + n > 44 or len(pack) >= 8):
            packs.append(pack)
            pack = []
            n = 0
        pack.append(ids)
        n += len(ids)
    if pack:
        packs.append(pack)

    def info(x):
        return {key: events[x][key] for key in ("title", "day", "summary")}

    answers = run(
        build,
        "narrative",
        [
            (
                digest(g),
                tc.NARRATIVE,
                ("narrative", [[info(x) for x in ids] for ids in g]),
            )
            for g in packs
        ],
        build.model.reconcile,
    )
    approved = {}
    for g in packs:
        for a in answers[digest(g)]:
            ids = [g[a["i"]][j] for j in a["ids"]]
            approved[digest(ids)] = dict(
                title=a["title"], summary=a["summary"], members=ids
            )
    print("validated tracks", len(approved))
    save("narratives", approved)
    return approved
