"""Versioned, auditable fact coverage, independent of the strict extractive score."""

from __future__ import annotations

import json
import re
from collections import Counter
from pathlib import Path

from scoring import _unique

RUBRIC = json.loads(Path(__file__).with_suffix(".json").read_text(encoding="utf-8"),
                    object_pairs_hook=_unique)


def slots(fact, rubric=RUBRIC):
    # AND across slots, OR within a slot. [] denotes a supporting source
    # (evidence coverage), not an additional value the question asks for.
    return rubric.get(fact, [[fact]])


def contains(text, token):
    if token.isascii() and token.isalnum():
        return bool(re.search(r"(?<![a-zA-Z0-9])" + re.escape(token) + r"(?![a-zA-Z0-9])", text))
    return token in text


def grade(row, raw, strict):
    """Reuse strict format / provenance checks. Never grant credit from the quote alone."""
    status = strict["status"]
    if status != "answer":
        return dict(correct=strict["correct"], end_to_end=strict["correct"] and not row["need"],
                    errors=strict["errors"], citations=[], uncited=[])
    claims = (json.loads(raw) if isinstance(raw, str) else raw)["claims"]
    hits = {h["id"]: h for h in row["hits"]}
    need = row["need"]
    rubric = row.get("rubric", RUBRIC)
    required = {(k, i) for k, fact in need.items() for i in range(len(slots(fact, rubric)))}
    seen, cited, citations = set(), set(), []
    for claim, audit in zip(claims, strict["citations"], strict=True):
        key = claim["id"]
        hit = hits.get(key)
        errors = [e for e in audit["errors"] if e not in ("missing_fact", "repeat")]
        covered = set()
        if not errors:
            group = hit["group"]
            fact = need[group]
            fields = slots(fact, rubric)
            if not hit["body_verified"] or not hit["supports"]:
                errors.append("unverified_source")
            elif not fields:
                if fact not in claim["answer"]:
                    errors.append("wrong_fact")
                else:
                    covered.add((group, -1))
            else:
                for i, variants in enumerate(fields):
                    if any(contains(claim["answer"], v) and contains(claim["quote"], v)
                           and contains(hit["excerpt"], v) for v in variants):
                        covered.add((group, i))
                if not covered:
                    errors.append("wrong_fact")
            if covered:
                if covered <= seen:
                    errors.append("repeat")
                seen.update(covered)
                cited.add(group)
        citations.append(dict(id=key, errors=errors, fields=sorted(i for _, i in covered)))
    errors = {e for c in citations for e in c["errors"]}
    if not required or row["support"] != "sufficient":
        errors.add("should_abstain")
    if required - seen:
        errors.add("incomplete")
    return dict(correct=not errors, end_to_end=not errors, errors=sorted(errors),
                citations=citations, uncited=sorted(need.keys() - cited))


def summary(rows):
    if not rows:
        return None
    answers = [r["facts"] for r in rows if r["status"] == "answer"]
    citations = [c for a in answers for c in a["citations"]]
    return dict(version=2, evaluated=len(rows), correct=sum(r["facts"]["correct"] for r in rows),
                end_to_end=sum(r["facts"]["end_to_end"] for r in rows),
                answers=len(answers), answered_correct=sum(a["correct"] for a in answers),
                citations=len(citations), bad_citations=sum(bool(c["errors"]) for c in citations),
                incomplete_sources=sum(bool(a["uncited"]) for a in answers),
                errors=dict(Counter(e for r in rows for e in r["facts"]["errors"])))
