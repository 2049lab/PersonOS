"""Recheck memories by source revision and period without retaining page cursors."""

from __future__ import annotations

import hashlib
import time

import collect
from channels import MEMORY, can_collect
from mcp import Failure, source_zone

RECHECK = 6 * 60 * 60
CURRENT = {"portrait", "letter", "graph"}
CACHE = {
    "portrait": "current",
    "portrait_history": "profile",
    "letter": "letter",
    "letter_history": "letter",
    "life_events": "life",
    "people": "person",
    "graph": "graph",
    "day": "chapter",
    "month": "chapter",
    "year": "chapter",
}


def reset(db, feature):
    """Forget freshness on a settings change, retaining only managed key hashes."""
    for kind in MEMORY[feature]:
        name = "memory:" + kind
        state = collect.get(db, name)
        if state:
            collect.mark(db, name, {"keys": state["keys"]})
    missing = set(collect.get(db, "unavailable", []))
    collect.mark(db, "unavailable", sorted(missing.difference(MEMORY[feature])))


def graph_pages(c, previous):
    # The graph revision covers edges and nodes beyond the first page.
    first = c.call("read_memory", kind="graph")
    if not isinstance(first, dict):
        raise Failure("incomplete-graph")
    if first.get("status") == "unavailable":
        return None
    items = first.get("items")
    if (
        first.get("kind") != "graph"
        or first.get("status")
        or first.get("partial")
        or first.get("error")
        or "next_cursor" not in first
        or not isinstance(items, list)
        or len(items) != 1
        or not isinstance(items[0], dict)
        or not all(isinstance(items[0].get(field), list) for field in ("nodes", "edges"))
    ):
        raise Failure("incomplete-graph")
    revision = items[0].get("revision")
    cursor = first["next_cursor"]
    if revision is not None and (not isinstance(revision, str) or not revision):
        raise Failure("graph-version")
    if cursor is not None and (not isinstance(cursor, str) or not cursor or not revision):
        raise Failure("graph-version")
    if revision and revision == previous:
        return []
    if cursor is None:
        return items
    remaining = collect.pages(c, "read_memory", kind="graph", cursor=cursor)
    if not remaining:
        raise Failure("incomplete-graph")
    return items + remaining


def digest(key):
    return hashlib.sha256(key.encode("utf8")).hexdigest()


def save(db, kind, state, rows, now, *, recent):
    # A complete collection can withdraw only the keys enrolled by this integration.
    # Earlier imports, other levels and records outside a date filter stay independent.
    known = set(state.get("keys", ()))
    written = collect.memory_rows(db, kind, rows)
    latest = {digest(key) for key in written}
    if recent:
        if latest <= known:
            return
        latest.update(known)
    else:
        removed = known - latest
        if removed:
            for key in collect.existing(db, CACHE[kind]):
                if digest(key) in removed:
                    collect.discard(db, CACHE[kind], key)
        state["checked"] = now
        if kind == "graph":
            state["revision"] = rows[0].get("revision")
    state["keys"] = sorted(latest)
    collect.mark(db, "memory:" + kind, state)


def refresh(db, c):
    """After initial reads, rotate through due archives one collection per run."""
    now = int(time.time())
    states = {
        kind: collect.get(db, "memory:" + kind, {})
        for feature, kinds in MEMORY.items()
        if can_collect(db, feature)
        for kind in kinds
    }
    due = {
        kind: state["checked"]
        for kind, state in states.items()
        if kind not in CURRENT and "checked" in state and now - state["checked"] >= RECHECK
    }
    # Retry temporarily unavailable collections in turn, without advancing their last good read.
    missing = [kind for kind in collect.get(db, "unavailable", []) if kind in states]
    priority = {kind: i + 1 for i, kind in enumerate(missing)}
    oldest = min(due, key=lambda k: (priority.get(k, 0), due[k]), default=None)
    for kind, state in states.items():
        full = kind in CURRENT or "checked" not in state or kind == oldest
        if kind == "graph":
            rows = graph_pages(c, state.get("revision"))
            if rows == []:
                if kind in missing:
                    missing.remove(kind)
                continue
        elif full:
            rows = collect.pages(c, "read_memory", kind=kind)
        elif kind == "day":
            end = collect.today(source_zone(c.zone))
            start = end - 2 * collect.DAY
            rows = collect.pages(c, "read_memory", kind=kind, start=str(start), end=str(end))
            if any(not str(start) <= row["period"] <= str(end) for row in rows or []):
                raise Failure("invalid-chapter-window")
        else:
            continue
        if kind in missing:
            missing.remove(kind)
        if rows is None:
            missing.append(kind)
            continue
        if kind in {"portrait", "letter"} and len(rows) > 1:
            raise Failure("invalid-current-memory")
        with db:
            save(db, kind, state, rows, now, recent=not full)
    with db:
        collect.mark(db, "unavailable", missing)
