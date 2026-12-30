"""Read-only verification after publication. Prints totals, never excerpts."""

import itertools
import json
import sqlite3
import sys
from collections import Counter, defaultdict
from contextlib import closing
from datetime import datetime, timezone
from types import SimpleNamespace
from pathlib import Path

from memory_decisions import (
    PERSONAL,
    check_dialogue,
    check_note,
    exact,
    overview,
    reconcile,
)


def verify_dialogue_sources(db):
    """Compare ordered turns, including the parent of every recut message."""

    def turns(schema):
        for sid, oid, label, domain, user, raw in db.execute(f"""
            select segment_id, observation_id, label_id, account_domain, user_id, entries
            from {schema}.kristal_segments
            where subtype='agent.session' and superseded=0
            order by observation_id, json_extract(data,'$.seq'), segment_id
        """):
            for e in json.loads(raw):
                yield (
                    sid,
                    (
                        oid,
                        label,
                        domain,
                        user,
                        e["source"],
                        e["at"],
                        e["role"],
                        e["content"],
                    ),
                )

    edges = set()
    for old, new in itertools.zip_longest(turns("source"), turns("main")):
        if old is None or new is None or old[1] != new[1]:
            raise ValueError("Dialogue changed from sealed input")
        edges.add((new[0], old[0]))
    actual = {
        tuple(r)
        for r in db.execute("""
        select p.segment_id, p.parent from main.timem_provenance p
        join main.kristal_segments s using(segment_id) where s.subtype='agent.session'
    """)
    }
    if actual != edges:
        raise ValueError("Incorrect dialogue provenance")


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
        decision_rows = []
        answers = {}
        decisions = Counter()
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
        verify_dialogue_sources(db)
        for r in db.execute("""select r.*,s.entries,s.subtype,s.account_domain,s.user_id,s.owner_app_id,m.data,m.content_template from timem_review r join main.kristal_segments s using(segment_id)
            join main.kristal_memories m using(memory_id)"""):
            check(r["segment_id"] not in leaves, "Multiple leaves")
            leaves.add(r["segment_id"])
            record = json.loads(r["data"])
            a = record["interpretation"]
            answers[r["segment_id"]] = a
            if "resolution" in a:
                if r["subtype"] == "note":
                    source = db.execute(
                        """select i.metadata,o.text,o.start_ms from main.timem_provenance p
                        join source.kristal_segments o on o.segment_id=p.parent
                        join source.kristal_segment_sources l on l.segment_id=o.segment_id
                        join source.kristal_items i using(item_id) where p.segment_id=?""",
                        (r["segment_id"],),
                    ).fetchall()
                    check(
                        len(source) == 1
                        and r["text"] in source[0]["text"]
                        and source[0]["start_ms"] == r["start_ms"],
                        "Unbound journal",
                    )
                    check_note(r["text"], json.loads(source[0]["metadata"]), a)
                else:
                    check(
                        r["subtype"] == "agent.session",
                        "Decision outside an owner source",
                    )
                decisions.update(x["status"] for x in a["resolution"]["events"])
                hit = record["hits"][0]
                check(
                    hit["text"]
                    == r["content_template"]
                    == "\n".join(a[k] for k in ("title", "summary", "memory"))
                    and hit["data"]["phase"] == a["kind"]
                    and hit["segments"] == [r["segment_id"]],
                    "Stale decision content",
                )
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
                exact(r["text"], a),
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
            if r["subtype"] == "agent.session" or "resolution" in a:
                decision_rows.append(
                    SimpleNamespace(
                        **{
                            k: r[k]
                            for k in (
                                "segment_id",
                                "observation_id",
                                "seq",
                                "subtype",
                                "account_domain",
                                "user_id",
                                "owner_app_id",
                                "text",
                            )
                        },
                        entries=json.loads(r["entries"]),
                        start_at=datetime.fromtimestamp(
                            r["start_ms"] / 1000, timezone.utc
                        ),
                    )
                )
            if r["subtype"] == "agent.session":
                sessions[r["observation_id"]] += 1
                original = json.loads(r["entries"])
                check_dialogue(r["text"], original, a)
                role_count.update(e["role"] for e in original)
                agent_evidence += len(a["evidence"])
                if a["kind"] in PERSONAL:
                    assigned += 1
        retired = {}
        if db.execute(
            "select 1 from sqlite_master where name='timem_retired'"
        ).fetchone():
            retired = dict(db.execute("select token,cutoff from timem_retired"))
        expected_retired = dict(retired)
        reconcile(decision_rows, answers, expected_retired, verify=True)
        check(retired == expected_retired, "Missing retired decision")
        check(dict(decisions) == stats.get("decisions", {}), "Decision totals")
        if "decisions" in stats:
            check(
                dict(
                    db.execute(
                        "select status,count(*) from timem_decisions group by status"
                    )
                )
                == decisions,
                "Missing decision citations",
            )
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
            "select memory_id,level,unit,data,content_template from main.kristal_memories where level in ('session','day')"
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
            expected_view = overview(
                content["hits"][0]["segments"], answers, stats["model"]
            )
            if expected_view:
                check(a == expected_view, "Stale decision overview")
                text = "\n".join(
                    a[k] for k in ("title", "summary", "memory", "open") if a[k]
                )
                check(
                    content["hits"][0]["text"] == r["content_template"] == text
                    and content["overview"] == a["summary"],
                    "Stale overview content",
                )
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
                        datetime.fromtimestamp(s["end_ms"] / 1000).date().isoformat()
                        for s in refs.values()
                    }
                    == {name},
                    "Invalid day",
                )
                days.update(refs.keys())
        check(sessions_seen == sessions, "Session coverage")
        check(all(n == 1 for n in days.values()), "Repeated daily evidence")
        check(
            dict(summary_counts) == {k: v for k, v in stats["views"].items() if v},
            "Incomplete views",
        )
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
