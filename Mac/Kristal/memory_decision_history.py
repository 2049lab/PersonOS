"""Owner-scoped, evidence-bound changes across observations of a sealed build."""

from __future__ import annotations

import hashlib
import json
import sqlite3
from collections import defaultdict
from contextlib import closing
from datetime import datetime

from memory_conclusions import DECISIONS


def binding(state, fields, evidence):
    """Identity and both values must be separate, literal parts of one owner quote."""
    if not isinstance(fields, dict) or evidence["role"] != "user":
        raise ValueError("Expected owner decision anchors")
    keys = {"object", "scope"}
    if state in DECISIONS:
        keys.add("value")
    if state in ("corrected", "withdrawn", "insufficient"):
        keys.add("replaces")
    if state not in (*DECISIONS, "withdrawn", "insufficient") or fields.keys() != keys:
        raise ValueError("Incomplete decision anchors")
    quote = evidence["quote"]
    spans = []
    for k in sorted(keys):
        word = fields[k]
        if (
            not isinstance(word, str)
            or not (2 if k in ("object", "scope") else 1) <= len(word) <= 96
            or not word.isprintable()
            or word.strip() != word
            or "█" in word
            or quote.count(word) != 1
        ):
            raise ValueError("Ambiguous decision anchor")
        pos = quote.index(word)
        if any(lo < pos + len(word) and pos < hi for lo, hi in spans):
            raise ValueError("Overlapping decision anchors")
        spans.append((pos, pos + len(word)))
    return fields


def fingerprint(*fields):
    return hashlib.sha256(
        json.dumps(fields, ensure_ascii=False, separators=(",", ":")).encode()
    ).hexdigest()


def occurrence(row, evidence):
    """Use the original turn's time, never the segment end or synchronization order."""
    if row.subtype == "note":
        return row.start_at, None, evidence["span"][0]
    cursor = 0
    a, b = evidence["span"]
    for entry in row.entries:
        start = row.text.index(" | ", cursor) + 3
        cursor = start + len(entry["content"][0]["text"])
        if start <= a < b <= cursor and entry["role"] == "user":
            at = datetime.fromisoformat(entry["at"].replace("Z", "+00:00"))
            if at.tzinfo is not None:
                return at, entry["source"]["locator"]["message_id"], a - start
    raise ValueError("Unbound decision time")


def identity(row, evidence):
    at, message, start = occurrence(row, evidence)
    micros = int(at.timestamp() * 1000) * 1000
    return micros, fingerprint(
        "citation",
        row.account_domain,
        row.user_id,
        row.observation_id,
        message,
        start,
        micros,
        evidence["quote"],
    )


def load_retired(db):
    stats = json.loads(db.execute("select metadata from timem_build").fetchone()[0])
    retired = {}
    if db.execute(
        "select 1 from sqlite_master where type='table' and name='timem_retired'"
    ).fetchone():
        retired = dict(db.execute("select token, cutoff from timem_retired"))
    if "retired_digest" in stats and stats["retired_digest"] != fingerprint(
        sorted(retired.items())
    ):
        raise ValueError("Retired decisions changed")
    return retired


def previous(path, rows=None, answers=None):
    """Only irreversible negative evidence survives a removed source. No copied text."""
    if not path.exists():
        return {}
    if path.is_symlink():
        raise PermissionError("Unexpected previous snapshot")
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as db:
        db.execute("begin")
        retired = load_retired(db)
        if rows is not None and any(
            r[1] == "anchor" for r in db.execute("pragma table_info(timem_decisions)")
        ):
            # A complete approved export can remove a current decision even if
            # no explicit correction replaces it. Block only its exact occurrence.
            present = {
                identity(row, e)[1]
                for row in rows
                if answers[row.segment_id].get("resolution")
                for e in answers[row.segment_id]["evidence"]
                if e["role"] == "user"
            }
            for token, at in db.execute(
                "select anchor, at_us from timem_decisions where is_current=1 and anchor is not null"
            ):
                if token not in present:
                    retired[token] = at
        return retired


def contested(path):
    """A session-only view cannot resolve a conflict by hiding an authored note."""
    if not path.exists():
        return set()
    if path.is_symlink():
        raise PermissionError("Unexpected formal snapshot")
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as db:
        db.execute("begin")
        if not any(
            r[1] == "anchor" for r in db.execute("pragma table_info(timem_decisions)")
        ):
            return set()
        return {
            key
            for (key,) in db.execute(
                "select anchor from timem_decisions where status in ('conflict','insufficient') and anchor is not null"
            )
        }


def resolve(rows, answers, retired):
    """Apply explicit links to fresh local projections. Never merge by topic alone."""
    groups = defaultdict(list)
    claims = []
    for row in rows:
        a = answers[row.segment_id]
        for event in a.get("resolution", {}).get("events", []):
            e = a["evidence"][event["ref"]]
            if event["state"] in DECISIONS or "binding" in event:
                event["at_us"], event["anchor"] = identity(row, e)
                claims.append(event)
            if "binding" not in event:
                continue
            fields = binding(event["state"], event["binding"], e)
            topic = (
                row.account_domain,
                row.user_id,
                row.owner_app_id,
                fields["object"],
                fields["scope"],
            )
            groups[topic].append((event["at_us"], row.observation_id, event))
    for topic, items in groups.items():
        link_group(topic, items, retired)
    for event in claims:
        if event["next"] is not None:
            retired[event["anchor"]] = event["at_us"]
        elif event["anchor"] in retired:
            event.update(status="superseded", current=False)


def link_group(topic, items, retired):
    # Start from original source time, independent of input order. Only explicit
    # replacements can retire a value, and only strictly earlier occurrences.
    items.sort(key=lambda item: (item[0], item[2]["id"]))
    by_value = defaultdict(list)
    targets = defaultdict(list)
    for at, oid, event in items:
        fields = event["binding"]
        if "value" in fields:
            by_value[fields["value"]].append((at, oid, event))
        if "replaces" in fields and event["previous"] is None:
            candidates = [
                old
                for t, other, old in by_value[fields["replaces"]]
                if other != oid and t < at and old["next"] is None
            ]
            if len(candidates) == 1:
                targets[candidates[0]["id"]].append((candidates[0], event))
            elif candidates:
                # Two independently cited predecessors cannot be distinguished
                # by their value. Never retire both on a single ambiguous edit.
                event.update(status="conflict", current=False)
            else:
                event.update(status="insufficient", current=False)
    for links in targets.values():
        if len(links) != 1:
            for old, change in links:
                old.update(status="conflict", current=False)
                change.update(status="conflict", current=False)
            continue
        old, change = links[0]
        if change["state"] == "insufficient":
            # A possible contradiction is evidence for review, not a retraction.
            old.update(status="conflict", current=False)
            change.update(status="insufficient", current=False)
            continue
        if not old["current"]:
            change.update(status="insufficient", current=False)
            continue
        old.update(next=change["id"], status="superseded", current=False)
        change.update(
            previous=old["id"],
            status=change["state"] if change["next"] is None else "superseded",
            current=change["state"] == "corrected" and change["next"] is None,
        )

    for at, _, event in items:
        fields = event["binding"]
        if (
            event["state"] in ("corrected", "withdrawn")
            and event["status"] != "conflict"
            and event.get("local_previous") is None
        ):
            token = fingerprint(*topic, fields["replaces"])
            retired[token] = max(retired.get(token, at), at)
        if event["next"] is not None and "value" in fields:
            token = fingerprint(*topic, fields["value"])
            retired[token] = max(retired.get(token, at + 1), at + 1)
    for at, _, event in items:
        fields = event["binding"]
        if "value" in fields and event["next"] is None:
            cutoff = retired.get(fingerprint(*topic, fields["value"]))
            if event["anchor"] in retired or (cutoff is not None and at < cutoff):
                event.update(status="superseded", current=False)
    # Two incompatible open claims cannot be resolved by recency. A correction
    # without a uniquely cited earlier value also leaves the question open.
    heads = [
        e for _, _, e in items if e["next"] is None and e["status"] != "superseded"
    ]
    values = {e["binding"]["value"] for e in heads if e["current"]}
    if len(values) > 1 or any(
        e["status"] in ("conflict", "insufficient") for e in heads
    ):
        for event in heads:
            if event["current"]:
                event.update(status="conflict", current=False)


def read(path, *, subject=None, scope=None):
    """Read current conclusions and their complete citation trails in one snapshot."""
    if not path.is_file() or path.is_symlink():
        return {"status": "waiting"}
    if (subject is None) != (scope is None):
        raise ValueError("Expected both object and scope")
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as db:
        db.row_factory = sqlite3.Row
        db.execute("begin")
        columns = {row[1] for row in db.execute("pragma table_info(timem_decisions)")}
        if not columns:
            return dict(status="unavailable", history=[], current=[], unresolved=[])
        modern = "subject" in columns
        if subject is not None and not modern:
            return dict(status="unavailable", history=[], current=[], unresolved=[])
        retired = load_retired(db) if modern else {}
        where, params = "", ()
        if subject is not None:
            where, params = "where d.subject=? and d.scope=?", (subject, scope)
        history = []
        for row in db.execute(
            f"""
            select d.*, s.text, i.item_id, i.metadata, json_extract(s.sources,'$[0].locator') locator,
              (select json_group_array(parent) from timem_provenance p
               where p.segment_id=d.segment_id) as parents
            from timem_decisions d join kristal_segments s using(segment_id)
              join kristal_segment_sources l using(segment_id) join kristal_items i using(item_id)
            {where} order by {"coalesce(d.at_us,d.start_ms*1000)" if modern else "d.start_ms"},
                json_extract(d.span,'$[0]'),d.event_id
        """,
            params,
        ):
            item = dict(row)
            body = item.pop("text")
            meta = json.loads(item.pop("metadata"))
            item.update(
                library=meta["library"],
                original=meta.get("original"),
                span=json.loads(item["span"]),
                parents=sorted(json.loads(item["parents"])),
                locator=json.loads(item["locator"] or "{}"),
            )
            a, b = item["span"]
            if (
                not item["parents"]
                or not 0 <= a < b <= len(body)
                or body[a:b] != item["quote"]
                or item["is_current"]
                and (
                    item["role"] != "user"
                    or item.get("anchor") in retired
                    or item["next_id"] is not None
                    or item["status"] not in DECISIONS
                )
            ):
                raise ValueError("Invalid decision citation")
            history.append(item)
        return dict(
            status="ready",
            edition=2 if modern else 1,
            history=history,
            current=[e for e in history if e["is_current"]],
            unresolved=[
                e for e in history if e["status"] in ("conflict", "insufficient")
            ],
        )


if __name__ == "__main__":
    import argparse
    from pathlib import Path

    parser = argparse.ArgumentParser(
        description="Read verified local decisions and source citations"
    )
    parser.add_argument("snapshot", type=Path)
    parser.add_argument("--subject")
    parser.add_argument("--scope")
    parser.add_argument(
        "--view", choices=("current", "history", "unresolved"), default="current"
    )
    args = parser.parse_args()
    if (args.subject is None) != (args.scope is None):
        parser.error("supply both --subject and --scope")
    result = read(args.snapshot.absolute(), subject=args.subject, scope=args.scope)
    print(
        json.dumps(
            {
                "status": result["status"],
                "edition": result.get("edition"),
                args.view: result.get(args.view, []),
            },
            ensure_ascii=False,
        )
    )
