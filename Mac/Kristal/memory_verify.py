"""Read-only verification after publication. Prints totals, never excerpts."""

import itertools
import json
import sqlite3
import sys
from collections import Counter, defaultdict
from contextlib import closing
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo

ZONE = ZoneInfo("Asia/Shanghai")


def verify(path):
    def check(ok, reason):
        if not ok:
            raise ValueError(reason)

    with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as db:
        db.execute(
            "attach database ? as source",
            ((path.parent / "inputs.db").as_uri() + "?mode=ro",),
        )
        stats = json.loads(db.execute("select metadata from timem_build").fetchone()[0])
        db.row_factory = sqlite3.Row
        role_count = Counter()
        sessions = Counter()
        leaves = set()
        quoted = 0
        assigned = 0
        agent_evidence = 0
        uncertain = Counter()
        days = Counter()
        check(
            db.execute("pragma integrity_check").fetchone()[0] == "ok", "Corrupt file"
        )
        check(not db.execute("pragma foreign_key_check").fetchone(), "Foreign key")
        old_ids = {
            r[0]
            for r in db.execute(
                "select segment_id from source.kristal_segments where superseded=0 and (subtype='agent.session' or ?=0)",
                (int(stats["preview"]),),
            )
        }
        old_used = {
            r[0] for r in db.execute("select distinct parent from timem_provenance")
        }
        check(old_used == old_ids, "Source coverage")
        check(
            not db.execute("""select 1 from timem_provenance p join main.kristal_segments s on s.segment_id=p.segment_id
          join source.kristal_segments o on p.parent=o.segment_id where s.label_id<>o.label_id or s.observation_id<>o.observation_id
          or s.account_domain<>o.account_domain or s.user_id<>o.user_id limit 1""").fetchone(),
            "Source changed",
        )
        for r in db.execute("""select r.*,s.entries,s.subtype,m.data from timem_review r join main.kristal_segments s using(segment_id)
            join main.kristal_memories m using(memory_id)"""):
            check(r["segment_id"] not in leaves, "Multiple leaves")
            leaves.add(r["segment_id"])
            a = json.loads(r["data"])["interpretation"]
            check(
                a["model"] == stats["model"]
                and a["summary"] == r["summary"]
                and a["title"] == r["title"],
                "Mismatched metadata",
            )
            check(
                a["summary"].strip()
                and a["memory"].strip()
                and len({a["memory"].strip(), a["summary"].strip(), r["text"].strip()})
                == 3,
                "Empty or unprocessed record",
            )
            check(
                a["quote"] and r["text"][slice(*a["span"])] == a["quote"],
                "Incorrect quote range",
            )
            quoted += 1
            if a["kind"] == "unknown":
                uncertain[r["subtype"]] += 1
            if r["subtype"] in ("doc", "image", "video", "file"):
                check(
                    a["kind"] not in ("action", "intent", "decision"),
                    "Reference attributed to a person",
                )
            if r["subtype"] == "agent.session":
                sessions[r["observation_id"]] += 1
                original = json.loads(r["entries"])
                cursor = 0
                intervals = []
                for e in original:
                    role_count[e["role"]] += 1
                    body = e["content"][0]["text"]
                    start = r["text"].index(" | ", cursor) + 3
                    cursor = start + len(body)
                    check(r["text"][start:cursor] == body, "Altered message")
                    intervals.append((start, cursor, e["role"]))
                check(
                    {e["role"] for e in original} == {e["role"] for e in a["evidence"]},
                    "One-sided review",
                )
                for e in a["evidence"]:
                    start, end = e["span"]
                    check(r["text"][start:end] == e["quote"], "Bad role quote")
                    check(
                        any(
                            lo <= start < end <= hi and role == e["role"]
                            for lo, hi, role in intervals
                        ),
                        "Bad role",
                    )
                    agent_evidence += 1
                if a["kind"] in ("action", "decision", "intent"):
                    check(a.get("support"), "Missing personal attribution")
                    assigned += 1
        check(len(leaves) == stats["segments"], "Missing records")
        expected = Counter()
        actual = Counter()
        for table, result in [("source", expected), ("main", actual)]:
            for r in db.execute(
                f"""select observation_id,unit_refs from {table}.kristal_segments
                         where superseded=0 and (subtype='agent.session' or (subtype='transcript.ambient' and ?=0))""",
                (int(stats["preview"]),),
            ):
                for unit in json.loads(r["unit_refs"]):
                    result[(r["observation_id"], unit["locator"]["message_id"])] += 1
        check(
            expected == actual and all(n == 1 for n in actual.values()),
            "Missing or repeated conversation turns",
        )
        sessions_seen = Counter()
        summary_counts = Counter()
        for r in db.execute(
            "select memory_id,level,unit,data from main.kristal_memories where level in ('session','day')"
        ):
            summary_counts[r["level"]] += 1
            content = json.loads(r["data"])
            refs = {
                row["segment_id"]: row
                for row in db.execute(
                    """select s.segment_id,s.observation_id,s.end_ms from main.kristal_memory_sources l join main.kristal_segments s using(segment_id) where l.memory_id=?""",
                    (r["memory_id"],),
                )
            }
            check(
                set(content["hits"][0]["segments"]) == set(refs) and refs,
                "Unlinked overview",
            )
            a = content["interpretation"]
            check(
                a["model"] == stats["model"]
                and a["evidence"]
                and set(a["evidence"]) <= refs.keys(),
                "Bad overview citation",
            )
            name = r["unit"].partition(":")[2]
            if r["level"] == "session":
                check(
                    {s["observation_id"] for s in refs.values()} == {name},
                    "Mixed sessions",
                )
                sessions_seen[name] += len(refs)
            else:
                check(
                    {
                        datetime.fromtimestamp(s["end_ms"] / 1000, ZONE)
                        .date()
                        .isoformat()
                        for s in refs.values()
                    }
                    == {name},
                    "Invalid day",
                )
                days.update(refs.keys())
        check(sessions_seen == sessions, "Session coverage")
        check(all(n == 1 for n in days.values()), "Repeated daily evidence")
        check(dict(summary_counts) == stats["views"], "Incomplete views")
        if not stats["preview"]:
            chat = defaultdict(set)
            for row in db.execute("""select s.segment_id,s.unit_refs,s.subtype,json_extract(i.metadata,'$.library') lib,i.item_id
              from main.kristal_segments s join main.kristal_segment_sources l using(segment_id)
              join main.kristal_items i using(item_id)"""):
                if row["lib"] == "Hi":
                    for ref in json.loads(row["unit_refs"]):
                        key = tuple(ref["locator"]["chars"])
                        check(key not in chat[row["item_id"]], "Repeated chat")
                        chat[row["item_id"]].add(key)
                if row["lib"] == "Hi" or row["subtype"] in (
                    "agent.session",
                    "note",
                    "transcript.ambient",
                ):
                    check(row["segment_id"] in days, "Missing daily evidence")
            for r in db.execute(
                "select item_id,payload from main.kristal_items where json_extract(metadata,'$.library')='Hi'"
            ):
                raw = json.loads(r["payload"])["content"][0]["text"]
                bounds = sorted(chat[r["item_id"]])
                check(
                    bounds
                    and bounds[0][0] == 0
                    and bounds[-1][1] == len(raw)
                    and all(a[1] == b[0] for a, b in itertools.pairwise(bounds)),
                    "Chat gap",
                )
            stats["messages"] = sum(map(len, chat.values()))
        stats.update(
            verified_quotes=quoted,
            role_quotes=agent_evidence,
            conversation_turns=len(expected),
            ai_messages=dict(role_count),
            explicit_personal_claims=assigned,
            unknown=dict(uncertain),
            daily_sources=len(days),
        )
        return stats


if __name__ == "__main__":
    print(
        json.dumps(verify(Path(sys.argv[1]).resolve(strict=True)), ensure_ascii=False)
    )
