"""Atomically publish a verified, self-contained Kristal read snapshot."""

import collections
import os
import sqlite3
import tempfile
from contextlib import closing
from dataclasses import replace
from datetime import UTC, datetime

from kristal.application.container import sql_repos
from kristal.domain.memory.model import BuildInput, MemoryRecord
from kristal.domain.observation.model import ObservationState
from kristal.domain.observation.repositories import CommitBatch
from kristal.infrastructure.clients.sqlite import SQLite
from memory_build import encode
from memory_decisions import check_dialogue, check_note, overview, reconcile
from memory_decision_history import contested, fingerprint, previous
from memory_refine import grounded
from memory_verify import verify_dialogue_sources
from memory_views import calendar_day, group_sources


def init(snapshot, target, segments):
    if target.exists() or snapshot.resolve() == target.resolve():
        raise FileExistsError("Expected fresh staging path")
    with closing(sqlite3.connect(target, uri=True)) as out, out:
        out.execute("ATTACH DATABASE ? AS src", (snapshot.as_uri() + "?mode=ro",))
        for (sql,) in out.execute(
            "select sql from src.sqlite_master where sql is not null and name not like 'sqlite_%' order by type desc"
        ):
            out.execute(sql)
        out.execute(
            "create temp table approved(item text primary key, observation text)"
        )
        out.executemany(
            "insert or ignore into approved values(?,?)",
            [(s.sources[0]["item_id"], s.observation_id) for s in segments],
        )
        out.execute(
            "insert into kristal_items select * from src.kristal_items where item_id in (select item from approved)"
        )
        out.execute(
            "insert into kristal_observations select * from src.kristal_observations where observation_id in (select observation from approved)"
        )
        for table in (
            "kristal_apps",
            "kristal_app_profiles",
            "kristal_permissions",
            "kristal_persons",
        ):
            out.execute(f"insert into {table} select * from src.{table}")
        out.execute(
            "create table timem_provenance(segment_id text, parent text, primary key(segment_id,parent))"
        )
        out.execute("create index timem_parent on timem_provenance(parent)")
        out.execute("create table timem_build(metadata text)")
        out.execute(
            "create view timem_review as select s.segment_id,s.observation_id,s.start_ms,s.end_ms,s.local_day,json_extract(s.data,'$.seq') seq,s.title,s.summary,s.text, json_extract(m.data,'$.interpretation.kind') phase,json_extract(m.data,'$.interpretation.memory') memory,json_extract(m.data,'$.interpretation.open') unresolved,json_extract(m.data,'$.interpretation.quote') quote,json_extract(m.data,'$.interpretation.span') span,m.memory_id from kristal_segments s join kristal_memory_sources l using(segment_id) join kristal_memories m using(memory_id) where m.level='segment'"
        )

        out.execute(
            "create table timem_retired(token text primary key, cutoff integer not null) without rowid"
        )
        out.execute("""create view timem_decisions as
            select r.segment_id, r.observation_id, r.memory_id, r.start_ms, r.end_ms,
                json_extract(d.value,'$.id') event_id,
                json_extract(d.value,'$.binding.object') subject,
                json_extract(d.value,'$.binding.scope') scope,
                json_extract(d.value,'$.binding.value') choice,
                json_extract(d.value,'$.binding.replaces') replaces,
                json_extract(d.value,'$.at_us') at_us,
                json_extract(d.value,'$.anchor') anchor,
                json_extract(d.value,'$.state') state,
                json_extract(d.value,'$.status') status,
                json_extract(d.value,'$.current') is_current,
                json_extract(d.value,'$.previous') previous_id,
                json_extract(d.value,'$.next') next_id,
                json_extract(e.value,'$.role') role,
                json_extract(e.value,'$.span') span,
                json_extract(e.value,'$.quote') quote
            from timem_review r join kristal_memories m using(memory_id)
            join json_each(m.data,'$.interpretation.resolution.events') d
            join json_each(m.data,'$.interpretation.evidence') e on e.key=json_extract(d.value,'$.ref')
        """)


def understood(s, a):
    if not grounded(s, a):
        raise ValueError("Invalid memory evidence")
    return replace(
        s,
        title=a["title"],
        summary=a["summary"],
        tags=[a["kind"]],
        revision=0,
        supersedes=[],
        superseded=False,
        created_at="",
        points=[a["quote"]],
    )


def write_native(build, target, rows, answers, views, *, derived=None, retired=None):
    key = build.key
    domain, user = key.account_domain, key.user_id
    model = build.model
    mt = model.memory_type
    stamp = datetime.now(UTC).isoformat()
    for group in group_sources(build, rows, "session").values():
        for row in group:
            answer = answers[row.segment_id]
            if (
                "evidence" in answer
                or "resolution" in answer
                or answer["kind"] in ("decision", "action", "intent")
            ):
                check_dialogue(row.text, row.entries, answer)
    if retired is None and derived is not None:
        # The Atlas projection can omit entire source items. Replay only visible
        # citations, keeping prior exclusions without leaking links to hidden rows.
        base = build.folder / "kristal.db"
        retired = previous(base)
        answers = dict(answers)
        reconcile(rows, answers, retired, withheld=contested(base))
    elif retired is None:
        retired = previous(build.folder / "kristal.db")
    reconcile(rows, answers, retired, verify=True)
    with closing(sqlite3.connect(target)) as conn, conn:
        conn.executemany("insert into timem_retired values(?,?)", retired.items())

    if not rows:
        if answers or any(views.values()) or derived:
            raise ValueError("Unbound empty snapshot")
        return

    def check_overview(children, data):
        expected = overview(
            [s.segment_id for s in children], answers, model.model.version
        )
        if expected and data != expected:
            raise ValueError("Stale decision overview")

    by_line = collections.defaultdict(list)
    for row in rows:
        if row.subtype != "agent.session" and "resolution" in answers[row.segment_id]:
            if row.subtype != "note":
                raise ValueError("Decision outside an owner source")
            check_note(row.text, build.info(row), answers[row.segment_id])
        by_line[row.observation_id].append(understood(row, answers[row.segment_id]))
    labels = {s.label for s in rows}
    db = SQLite(path=str(target))
    try:
        repos = sql_repos(db)
        repos.labels.ensure(domain, user, list(labels))
        for oid, items in by_line.items():
            obs = repos.observations.get(domain, user, oid)
            if not obs:
                raise ValueError("No observation")
            obs.start_at = min(s.start_at for s in items)
            obs.end_at = max(s.end_at for s in items)
            obs.state = ObservationState()
            obs.pending = []
            obs.tail_days = []
            changes = repos.segments.commit(
                CommitBatch(observation=obs, new_segments=items)
            )
            if len(changes) != len(items):
                raise ValueError("Segment commit mismatch")
        revision = repos.segments.latest_revision(domain, user)
        if revision != len(rows):
            raise ValueError("Wrong revision")

        def save(inp, draft):
            label = inp.label
            if label not in labels:
                repos.labels.ensure(domain, user, [label])
                labels.add(label)
            rec = MemoryRecord(
                MemoryRecord.id_of(key, mt, inp.unit, draft.index),
                domain,
                user,
                mt,
                inp.unit,
                draft.level,
                draft.content_template,
                draft.data,
                draft.start_at,
                draft.end_at,
                label.label_id(domain, user),
                label,
                list(draft.sources),
                revision,
                created_at=stamp,
                updated_at=stamp,
            )
            if not repos.memories.save(rec, reason="created"):
                raise ValueError("Rejected memory")

        for row in rows:
            inp = replace(build.prepare(row), extra={"result": answers[row.segment_id]})
            save(inp, model.generate(inp, None)[0])
        for level, results in views.items():
            groups = group_sources(build, rows, level)
            if set(results) != set(groups):
                raise ValueError("Incomplete grouping")
            for name, children in groups.items():
                data = results[name]
                check_overview(children, data)
                if not data["evidence"] or not set(data["evidence"]) <= {
                    s.segment_id for s in children
                }:
                    raise ValueError("Unreferenced summary")
                inp = BuildInput(
                    key,
                    level + ":" + name,
                    primary=tuple(
                        replace(build.prepare(s).primary[0], ref=f"c{i}")
                        for i, s in enumerate(children)
                    ),
                )
                save(inp, model.overview(inp, level, data))
        for unit, level, children, data in derived or ():
            if level in ("session", "day"):
                data = (
                    overview(
                        [s.segment_id for s in children], answers, model.model.version
                    )
                    or data
                )
            inp = BuildInput(
                key,
                unit,
                primary=tuple(
                    replace(build.prepare(s).primary[0], ref=f"c{i}")
                    for i, s in enumerate(children)
                ),
            )
            save(inp, model.overview(inp, level, data))
        if not repos.cursors.advance(domain, user, mt, 0, revision):
            raise ValueError("Cursor failure")
    finally:
        db.close()


def publish(build, rows, parents, answers, views, *, preview=False, retired=None):
    folder = build.folder
    dest = folder / ("preview.db" if preview else "kristal.db")
    if retired is None:
        retired = previous(dest, rows, answers)
    source_ids = {sid for refs in parents.values() for sid in refs}
    if set(answers) != set(parents) or len(rows) != len(answers):
        raise ValueError("Incomplete production")
    if not preview and (
        source_ids != set(build.live)
        or set(views.get("session", {}))
        != {s.observation_id for s in build.ss if s.subtype == "agent.session"}
    ):
        raise ValueError("Uncovered input")
    lib = lambda s: (
        "ChatGPT" if s.subtype == "agent.session" else build.info(s)["library"]
    )
    stats = {
        "model": build.model.model.version,
        "original_segments": len(source_ids),
        "segments": len(rows),
        "by_library": collections.Counter(lib(s) for s in rows),
        "views": {k: len(v) for k, v in views.items()},
        "days_with_evidence": len({calendar_day(s) for s in rows}),
        "kind": collections.Counter(a["kind"] for a in answers.values()),
        "decisions": collections.Counter(
            event["status"]
            for a in answers.values()
            for event in a.get("resolution", {}).get("events", [])
        ),
        "preview": preview,
    }
    with tempfile.TemporaryDirectory(dir=folder) as stage:
        target = type(folder)(stage) / "new.db"
        init(folder / "inputs.db", target, rows)
        write_native(build, target, rows, answers, views, retired=retired)
        with closing(sqlite3.connect(target, uri=True)) as conn, conn:
            conn.executemany(
                "insert into timem_provenance values(?,?)",
                ((sid, p) for sid, refs in parents.items() for p in refs),
            )
            conn.execute(
                "attach database ? as source",
                ((folder / "inputs.db").as_uri() + "?mode=ro",),
            )
            verify_dialogue_sources(conn)
            stats["retired_digest"] = fingerprint(sorted(retired.items()))
            conn.execute("insert into timem_build values(?)", (encode(stats),))
            conn.commit()
            conn.execute("detach database source")
            conn.execute("pragma wal_checkpoint(truncate)")
            conn.execute("pragma journal_mode=delete")

            def one(query):
                return conn.execute(query).fetchone()[0]

            checks = [
                one("pragma quick_check") == "ok",
                one("select count(*) from timem_review") == len(rows),
                dict(
                    conn.execute(
                        "select status,count(*) from timem_decisions group by status"
                    )
                )
                == stats["decisions"],
                one("select count(distinct parent) from timem_provenance")
                == len(source_ids),
                one("select count(*) from kristal_memories")
                == len(rows) + sum(map(len, views.values())),
                one(
                    "select count(*) from kristal_memory_sources l left join kristal_segments s using(segment_id) where s.segment_id is null or s.superseded"
                )
                == 0,
                one(
                    "select count(*) from timem_review where quote is null or memory is null or instr(text,quote)=0"
                )
                == 0,
                one(
                    "select count(*) from kristal_memories m left join kristal_permission_labels p using(label_id) where p.label_id is null"
                )
                == 0,
            ]
            if not all(checks):
                raise ValueError("Invalid native snapshot")
        os.replace(target, dest)
    temp = dest.with_suffix(".tmp")
    temp.write_text(encode(stats))
    temp.replace(dest.with_suffix(".json"))
    print(encode(stats))
