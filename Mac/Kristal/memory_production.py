"""Explicitly authorized memory production for a pinned local snapshot.

Invoked in the private PersonOS runtime. No path, model or credentials are
accepted from the input corpus. Only a completed, verified snapshot is published.
"""

from __future__ import annotations

import fcntl
import json
import os
import sys
from collections import Counter
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from kristal.application.container import sql_repos
from kristal.infrastructure.clients.sqlite import SQLite
from memory_build import Build
from memory_decision_history import contested, previous
from memory_decisions import owner_note, reconcile
from memory_publish import publish
from memory_refine import audit_dialogues, finish, review_conclusions, verify_claims
from memory_report import report
from memory_segments import Cutting
from memory_views import group_sources, summaries


def approved(folder):
    if folder.is_symlink() or folder.stat().st_mode & 0o077:
        raise PermissionError("Expected private production directory")
    for name in ("inputs.db", "approval.json"):
        path = folder / name
        if path.is_symlink() or not path.is_file() or path.stat().st_mode & 0o077:
            raise PermissionError("Missing private snapshot")
    return json.loads((folder / "approval.json").read_text())


def open_build(folder, *, local_model=None):
    approved(folder)
    db = SQLite(path=str(folder / "inputs.db"))
    try:
        repos = sql_repos(db)
        ss = repos.segments.query_user(
            "default", "local", owner_app_ids=["personos"], light=False
        )
        meta = {
            r["item_id"]: json.loads(r["metadata"])
            for r in db.fetch_all("select item_id,metadata from kristal_items")
        }
        return Build(folder, ss, meta, local_model=local_model)
    finally:
        db.close()


def prepare(build, kinds, workers):
    cut = Cutting(build, kinds)
    cut.plan("cuts", workers)
    cut.stages(workers)
    rows, parents = cut.build_segments()
    if len(parents) != len(rows):
        raise ValueError("Repeated segment")
    return rows, parents


def sessions(build, workers, *, full=False):
    rows, parents = prepare(build, {"agent.session"}, workers)
    originals = [s for s in build.ss if s.subtype == "agent.session"]
    if {p for refs in parents.values() for p in refs} != {
        s.segment_id for s in originals
    }:
        raise ValueError("Chat evidence lost")

    def messages(items):
        return Counter(
            (
                s.observation_id,
                e["source"]["locator"]["message_id"],
                e["role"],
                e["content"][0]["text"],
            )
            for s in items
            for e in s.entries
        )

    if messages(originals) != messages(rows):
        raise ValueError("Missing or repeated turns")
    if not rows:
        if not full:
            preview(build, [], {}, {}, workers, previous(build.folder / "kristal.db"))
        return {}
    a = finish(build, rows, "session_parts", workers)
    if len(a) != len(rows):
        raise ValueError("Missing session parts")

    reviewed = audit_dialogues(build, rows, a, workers)
    verify_claims(build, reviewed, workers)
    print(
        "role checks",
        dict(Counter((a[k]["kind"], r["kind"]) for k, r in reviewed.items())),
    )
    groups = group_sources(build, rows, "session")
    if set(groups) != {s.observation_id for s in originals}:
        raise ValueError("Missing conversations")
    review_conclusions(build, groups, reviewed, workers)
    if not full:
        preview(
            build,
            rows,
            parents,
            reviewed,
            workers,
            previous(build.folder / "kristal.db"),
        )
    return reviewed


def preview(build, rows, parents, answers, workers, retired):
    projected = {s.segment_id: answers[s.segment_id] for s in rows}
    retired = dict(retired)
    for token, at in previous(build.folder / "preview.db", rows, projected).items():
        retired[token] = max(at, retired.get(token, at))
    reconcile(rows, projected, retired, withheld=contested(build.folder / "kristal.db"))
    groups = group_sources(build, rows, "session")
    rollups = summaries(build, groups, projected, "session", workers)
    publish(
        build,
        rows,
        {s.segment_id: parents[s.segment_id] for s in rows},
        projected,
        {"session": rollups},
        preview=True,
        retired=retired,
    )
    report(build.folder / "preview.db")


def run(folder, mode, workers, *, local_model=None):
    build = open_build(folder, local_model=local_model)
    try:
        produce(build, mode, workers)
    finally:
        build.store.close()
        if build.transport:
            build.transport.client.close()


def produce(build, mode, workers):
    if mode == "sessions":
        sessions(build, workers)
        return
    if mode == "sources":
        cut = Cutting(build)
        cut.plan("cuts", workers)
        cut.stages(workers)
        rows, parents = cut.build_segments()
        selected = [r for r in rows if r.subtype != "agent.session"]
        answers = finish(build, selected, "enriched", workers)
        print("non-session coverage", len(answers), len(selected))
        return
    if mode != "all":
        raise ValueError("Unknown job")
    reviewed = sessions(build, workers, full=True)
    rows, parents = prepare(build, None, workers)
    rest = [r for r in rows if r.subtype != "agent.session"]
    answers = finish(build, rest, "enriched", workers)
    answers.update(reviewed)
    if len(answers) != len(rows):
        raise ValueError("Unresolved source evidence")
    notes = {
        r.segment_id: [r]
        for r in rest
        if r.subtype == "note" and owner_note(build.info(r))
    }
    if notes:
        review_conclusions(build, notes, answers, workers)
    retired = previous(build.folder / "kristal.db", rows, answers)
    reconcile(rows, answers, retired)
    rollups = summaries(
        build, group_sources(build, rows, "session"), answers, "session", workers
    )
    days = summaries(build, group_sources(build, rows, "day"), answers, "day", workers)
    views = {"session": rollups, "day": days}
    publish(build, rows, parents, answers, views, retired=retired)
    report(build.folder / "kristal.db")
    preview(
        build,
        [s for s in rows if s.subtype == "agent.session"],
        parents,
        answers,
        workers,
        retired,
    )


def main():
    os.umask(0o077)
    folder = Path.home() / "Library/Application Support/PersonOS/TiMem/production"
    if not folder.is_dir():
        raise FileNotFoundError("No approved build")
    mode = sys.argv[1]
    workers = int(sys.argv[2])
    if not 1 <= workers <= 36:
        raise ValueError("Worker count")
    with (folder / "producer.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if approved(folder)["endpoint"] == "offline":
            from local_reflection import open_model

            with open_model(folder.parent.parent) as model:
                if model is None:
                    raise RuntimeError("Approved local model unavailable")
                run(folder, mode, workers, local_model=model)
        else:
            run(folder, mode, workers)


if __name__ == "__main__":
    main()
