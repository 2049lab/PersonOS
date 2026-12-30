"""Fixed labels are used after retrieval only. Never reorder or add hits."""

from __future__ import annotations

import json
from collections import Counter
from datetime import datetime
from pathlib import Path

HERE = Path(__file__).resolve().parent
FLAGS = ("duplicate", "stale", "namesake", "other_project")


def _unique(pairs):
    if len(dict(pairs)) != len(pairs):
        raise ValueError("Duplicate fixture key")
    return dict(pairs)


def suite(directory=HERE):
    def load(name):
        return json.loads((directory / name).read_text(encoding="utf-8"), object_pairs_hook=_unique)

    docs, cases = load("originals.json"), load("questions.json")
    times = {datetime.fromisoformat(doc["at"]) for doc in docs.values()}
    if len(times) != len(docs) or any(t.tzinfo is None for t in times):
        raise ValueError("Need unambiguous timestamps and stable recency order")
    for k, doc in docs.items():
        if "copy" in doc:
            base = docs[doc["copy"]]
            if "copy" in base or any(base.get(f) != doc.get(f) for f in ("project", "person")):
                raise ValueError(f"Invalid copy group: {k}")
    for field in ("id", "question"):
        if len({q[field] for q in cases}) != len(cases):
            raise ValueError(f"Duplicate {field}")
    for q in cases:
        need, stale = q["need"], set(q.get("stale", []))
        if bool(need) == bool(q.get("why")) or stale.intersection(need):
            raise ValueError(f"Contradictory answer labels: {q['id']}")
        for key in stale.union(need):
            doc = docs[key]
            if "copy" in doc or q.get("project", doc["project"]) != doc["project"]:
                raise ValueError(f"Invalid target: {q['id']} {key}")
            if "person" in q and doc.get("person") != q["person"]:
                raise ValueError(f"Incorrect namesake: {q['id']} {key}")
        for key, quote in need.items():
            for k, doc in docs.items():
                if doc.get("copy", k) == key and (not quote or quote not in doc["text"]):
                    raise ValueError(f"Missing evidence: {q['id']} {k}")
        if "withdraw" in q and (len(need) != 1 or any(d.get("copy") in need for d in docs.values())):
            raise ValueError(f"Use an unambiguous withdrawal target: {q['id']}")
    return docs, cases


def score(docs, case, hits):
    need = case["need"]
    found, seen = {}, set()
    ranked = []
    for rank, hit in enumerate(hits, 1):
        key = hit["id"]
        doc = docs[key]
        group = doc.get("copy", key)
        flags = []
        if group in seen:
            flags.append("duplicate")
        seen.add(group)
        if group in case.get("stale", []):
            flags.append("stale")
        target, actual = case.get("person"), doc.get("person")
        if target and actual and target != actual and target.split("·")[0] == actual.split("·")[0]:
            flags.append("namesake")
        if "project" in case and doc["project"] != case["project"]:
            flags.append("other_project")

        # A matching title or a document ID alone cannot establish the fact.
        excerpt = hit["excerpt"]
        grounded = bool(excerpt) and excerpt in doc["text"]
        supports = grounded and group in need and need[group] in excerpt
        if supports:
            found.setdefault(group, rank)
        ranked.append(dict(hit, rank=rank, source=doc["source"], at=doc["at"], group=group,
                           flags=flags, body_verified=grounded, supports=supports))

    missing = [key for key in need if key not in found]
    return dict(id=case["id"], question=case["question"], group=case["group"],
                need=need, why=case.get("why"), hits=ranked, ranks=found, missing=missing,
                id_hit=bool(seen.intersection(need)) if need else None,
                hit=bool(found) if need else None, complete=not missing if need else None)


def summarize(rows):
    positives = [r for r in rows if r["need"]]
    negative = [r for r in rows if not r["need"]]
    multi = [r for r in positives if len(r["need"]) > 1]
    hits = [h for r in rows for h in r["hits"]]
    sources = Counter(h["source"] for h in hits)
    return dict(
        questions=len(rows), answerable=len(positives), id_hit=sum(r["id_hit"] for r in positives),
        hit=sum(r["hit"] for r in positives), complete=sum(r["complete"] for r in positives),
        multi=len(multi), multi_complete=sum(r["complete"] for r in multi),
        insufficient=len(negative), insufficient_nonempty=sum(bool(r["hits"]) for r in negative),
        results=len(hits), sources=dict(sources),
        flags={f: dict(results=sum(f in h["flags"] for h in hits),
                       questions=sum(any(f in h["flags"] for h in r["hits"]) for r in rows),
                       first=sum(h["rank"] == 1 and f in h["flags"] for h in hits))
               for f in FLAGS},
    )


GAPS = json.loads((HERE / "gaps.json").read_text())


def support_state(row, annotations=GAPS):
    if row["complete"]:
        return "sufficient"
    if row["hit"]:
        return "partial"
    if row["need"]:
        return "missing"
    gaps = annotations.get(row["id"], {})
    if any(h["id"] in gaps and gaps[h["id"]] in h["excerpt"] for h in row["hits"]):
        return "explicit_gap"
    return "no_basis"


# Only these reviewed synthetic corpora are eligible for provider runs.
CORPORA = {
    "baseline": "be13e46f5f0e78d96648b71c7ff019145d4c330a134aaf455a37be8e02bb9b21",
    "blind": "55ef0c4e5665934642c760fd8014b4ceb9bd2ed24ba98880b699dc856c6ca03d",
}
