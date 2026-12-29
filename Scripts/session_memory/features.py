"""Use the v4.4 stream report's AI profiles on the same visible sessions as L2."""

from __future__ import annotations

import json
from collections import defaultdict
from importlib.util import find_spec
from types import SimpleNamespace

import audit
import local_inputs as inputs
import review_graph
import run as stream_stats
import story_sources
import term_review
from reading import digest, encode, messages

ALL = "ai_all"
LEXICAL = bool(find_spec("jieba"))
VERSION = (stream_stats.VERSION, "ai-2", LEXICAL)


def _room(obj):
    return story_sources._discovery_thread(
        "PersonOS", obj["payload"], obj["external_id"]
    )


def _prompts(obj):
    """Keep counted user turns even when no authored words can be extracted."""
    for _, key, row, _, _ in messages(obj):
        if row["role"] == "user":
            yield key, row["at"], story_sources._owner_message(row, None, True)


def input_fingerprint(obj):
    """Hash the original prompt syntax used by code signals. Never persist this text."""
    return digest([obj["metadata"]["source"], _room(obj), list(_prompts(obj))])


def pending(db, access):
    cached = dict(db.execute("select source,stamp from features"))
    groups = defaultdict(list)
    versions = {}
    for source, item, version, fingerprint in db.execute("""
        select source,item,version,
               coalesce(json_extract(reading,'$.l1_fingerprint'),version)
        from sessions order by item
    """):
        versions[item] = version
        groups[source].append((item, fingerprint))
        groups[ALL].append((item, fingerprint))
    result = {}
    for source, entries in groups.items():
        stamp = digest([access, VERSION, entries])
        if stamp != cached.get(source):
            # Each snapshot must still match the current version of every member.
            result[source] = stamp, {item: versions[item] for item, _ in entries}
    return result


def samples(items, members, seen, counts):
    """Just like the report, count authored prompts only, with the original syntax side by side."""
    for obj in items:
        source, item = obj["metadata"]["source"], obj["item_id"]
        if members.get(item) != obj["version"]:
            continue
        if item in seen[ALL]:
            raise ValueError("Duplicate source item")
        seen[ALL].add(item)
        seen[source].add(item)
        room = _room(obj)
        totals = counts.setdefault(source, {"sessions": 0, "user": 0, "text": 0})
        totals["sessions"] += 1
        for key, at, words in _prompts(obj):
            totals["user"] += 1
            if words:
                totals["text"] += 1
                yield (
                    (room, key),
                    source if source in (*inputs.CODE, "ChatGPT") else inputs.AI,
                    room,
                    at,
                    None,
                    words,
                    True,
                )


def refresh(db, inventory, snapshot, latest):
    dirty = pending(db, inventory.access)
    if not dirty:
        return
    with db:
        db.executemany("delete from features where source=?", [(k,) for k in dirty])
    members = {k: v for _, group in dirty.values() for k, v in group.items()}
    required = [inventory.versions[item][3] for item in members]
    seen = defaultdict(set)
    events = defaultdict(list)
    structures, counts = {}, {}
    records = samples(snapshot(required), members, seen, counts)
    # The report groups generic assistants under "AI 输入". Preserve the
    # connector name in metadata and in the per-source read API.
    labels = {
        story_sources._discovery_thread("PersonOS", {}, inventory.versions[k][3]): s
        for k, s in db.execute("select item,source from sessions")
        if k in members
    }
    for _, event in inputs._messages(records, structures):
        events[labels[event[1]]].append(event)
    cache = dict(db.execute("select hash,decision from term_labels"))
    model = db.execute("select model from term_labels limit 1").fetchone()
    for source, (stamp, group) in dirty.items():
        if seen[source] != group.keys():
            continue
        if source == ALL:
            rows = [
                e
                for name, entries in events.items()
                for e in stream_stats.scoped_events(name, entries)
            ]
        else:
            rows = events[source]
        kind = "agent" if source in inputs.CODE else "prompt"
        # Only owner prompts are present. The report never invokes the peer contrast kernel here.
        result = stream_stats.one(
            kind,
            rows,
            [],
            SimpleNamespace(contrast=None),
            structures.get(source),
            use_jieba=LEXICAL,
        )
        if model:
            name = source if source in (*inputs.CODE, "ChatGPT") else inputs.AI
            scope = (
                {"samples": {}, "ai_all": result}
                if source == ALL
                else {"samples": {name: result}}
            )
            active, _ = term_review.plan(scope, model[0], cache)
            term_review.attach(scope, cache, active, model[0])
            review_graph.attach(result)
        result["agents"] = counts if source == ALL else counts[source]
        payload = encode(result)
        current = latest()
        if all(inventory.valid(k, current) for k in group):
            with db:
                db.execute(
                    "insert into features values(?,?,?)", (source, stamp, payload)
                )


def report(db):
    samples = {
        s: json.loads(blob)
        for s, blob in db.execute("select source,data from features")
    }
    total = samples.pop(ALL, None)
    if not total:
        return {"state": "refreshing" if samples else "empty"}
    result = {
        "version": stream_stats.VERSION,
        "params": stream_stats.RULES,
        "terms": [],
        "activity": {},
        "samples": samples,
        "ai_all": total,
        "agents": total["agents"],
    }
    result["audit"] = audit.check(result)
    return result


def read(db, key):
    if key:
        row = db.execute("select data from features where source=?", (key,)).fetchone()
        return json.loads(row[0]) if row else None
    return {
        s: {"inputs": n, "words": w, "pairs": p}
        for s, n, w, p in db.execute("""
        select source,json_extract(data,'$.rows'),
            (select count(*) from json_each(data,'$.words')),
            json_array_length(data,'$.pairs') from features order by source""")
    }
