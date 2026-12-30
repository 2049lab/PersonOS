"""Summaries read only verified interpretations, in event order."""

import hashlib
import json
from collections import defaultdict

from memory_build import encode, safe
from memory_decisions import overview
from memory_segments import batches
from timem.production import SYNTHESIS


def calendar_day(row):
    # A completed memory cannot be placed before its last source event.
    return row.end_at.astimezone().date().isoformat()


def group_sources(build, rows, level):
    groups = defaultdict(list)
    for row in sorted(rows, key=lambda r: (r.start_at, r.seq, r.segment_id)):
        source = build.info(row)
        if level == "session":
            if row.subtype == "agent.session":
                groups[row.observation_id].append(row)
        elif level == "day":
            if (
                row.subtype in {"note", "agent.session", "transcript.ambient"}
                or source["library"] == "Hi"
            ):
                groups[calendar_day(row)].append(row)
        else:
            raise ValueError("Unknown view")
    return groups


def summaries(build, groups, answers, level, workers):
    requests = []
    resolved = {}
    for key, rows in groups.items():
        parts = []
        if not rows:
            raise ValueError("Empty rollup")
        bound = overview(
            [s.segment_id for s in rows], answers, build.model.model.version
        )
        if bound:
            resolved[key] = bound
            continue
        for s in rows:
            a = answers[s.segment_id]
            parts.append(
                {
                    "time": s.end_at.astimezone().strftime("%Y-%m-%d %H:%M"),
                    "source": build.prepare(s).primary[0].material,
                    "kind": a["kind"],
                    "title": safe(a["title"]),
                    "memory": safe(a["memory"]),
                    "summary": safe(a["summary"]),
                    "open": safe(a["open"]),
                }
            )
        requests.append((key, rows, parts))

    def infer(round_name, requests):
        rows = []
        for key, original, parts in requests:
            view = (
                "单次 AI 会话"
                if level == "session"
                else "当日本地时间的记录 " + key.split("/")[0]
            )
            fp = hashlib.sha256(
                encode(
                    [
                        SYNTHESIS,
                        build.model.model.version,
                        view,
                        [s.segment_id for s in original],
                        parts,
                    ]
                ).encode()
            ).hexdigest()
            rows.append((key, fp, level, (view, parts)))
        cache = {}

        def pending():
            known = {
                sid: (fp, json.loads(raw))
                for sid, fp, raw in build.store.execute(
                    "select id,hash,answer from results where stage=?", (round_name,)
                )
            }
            todo = []
            for row in rows:
                sid, fp = row[:2]
                if (
                    sid in known
                    and known[sid][0] == fp
                    and known[sid][1]["summary"] != known[sid][1]["memory"]
                ):
                    cache[sid] = known[sid][1]
                else:
                    todo.append(row)
            return todo

        def generate(batch):
            return build.model.compose(
                [(key, *payload) for key, fp, lib, payload in batch]
            )

        for i in (6, 2, 1):
            queue = pending()
            if not queue or not workers:
                break
            build.run(round_name, batches(queue, i, 23000), generate, workers)
        if pending():
            raise ValueError("Incomplete summaries")
        return cache

    # Very busy days are reduced in chronological order. Preserve every edge.
    partial = []
    owners = defaultdict(list)
    for key, original, parts in requests:
        if len(encode(parts)) < 30000:
            continue
        start = 0
        size = 0
        for i, p in enumerate(parts):
            if size + len(encode(p)) > 15000:
                child = key + "/" + str(start)
                partial.append((child, original[start:i], parts[start:i]))
                owners[key].append((child, start))
                size = 0
                start = i
            size += len(encode(p))
        child = key + "/" + str(start)
        partial.append((child, original[start:], parts[start:]))
        owners[key].append((child, start))
    middle = infer(level + "_block", partial)
    final = []
    for key, original, parts in requests:
        if key in owners:
            parts = [
                {k: safe(middle[c][k]) for k in ("summary", "memory", "open")}
                for c, _ in owners[key]
            ]
        final.append((key, original, parts))
    results = infer(level, final)
    for key, answer in results.items():
        indices = answer["evidence"]
        if key in owners:
            indices = [
                start + i
                for j in indices
                for c, start in [owners[key][j]]
                for i in middle[c]["evidence"]
            ]
        answer["evidence"] = [groups[key][i].segment_id for i in indices]
    return {**results, **resolved}
