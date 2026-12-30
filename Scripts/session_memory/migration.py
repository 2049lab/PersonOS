"""Read-only session handoff checks and an isolated rehearsal. See docs/session-migration.md."""

from __future__ import annotations

import argparse
import fcntl
import hashlib
import json
import os
import re
import sqlite3
import stat
import sys
import time
from contextlib import closing, contextmanager
from datetime import datetime
from itertools import groupby
from pathlib import Path
from uuid import uuid4

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path[:0] = [str(HERE), str(ROOT / "Mac/Kristal"), str(ROOT / "Scripts/stream_stats")]

import changes
import merge_plan
import project_paths
import project_structure
import session_readings
import story_sources
import timeline
from reading import digest, encode
from session_readings import RECIPE, checked_route

STAGES = ("changes", "paths", "structure", "assignments")
TABLES = {
    "sessions": "id", "parts": "id,fingerprint", "dependencies": "id,parent,child",
    "validation": "id,fingerprint", "timeline_inputs": "id", "contributions": "id,day",
    "features": "source", "term_labels": "hash", "service": "id", "authority": "id", "state": "id",
    **{"session_" + stage: "id" for stage in STAGES},
}
QUEUE = Path("TiMem/sessions")
BINDING = Path("Runtime/session-memory")
ROUTE = Path("Scripts/session_memory/route.json")
MARKERS = ("timeline.enabled", "l3.enabled")


class Refused(Exception):
    """Never forward exception strings, paths, credentials or database values."""


class Parser(argparse.ArgumentParser):
    def error(self, message):
        raise Refused("arguments")


def require(condition, issue):
    if not condition:
        raise Refused(issue)


def private(path, *, folder=False):
    info = path.lstat()
    kind = stat.S_ISDIR(info.st_mode) if folder else stat.S_ISREG(info.st_mode) and info.st_nlink == 1
    require(kind and info.st_uid == os.getuid() and not info.st_mode & 0o077, "permissions")
    return info


def descriptor(path):
    require(private(path).st_size <= 4096, "descriptor")
    return json.loads(path.read_bytes())


def legacy_route(support):
    # Never run code, read provider configuration, or follow a release outside this installation.
    base = support / BINDING
    current = base / "current"
    try:
        release = current.resolve(strict=True)
        require(not base.is_symlink() and not base.parent.is_symlink() and current.is_symlink()
                and release.parent == base.resolve() and not (release / "Scripts").is_symlink()
                and not (release / ROUTE.parent).is_symlink(), "route")
        value = descriptor(release / ROUTE)
        require(set(value) == {"model", "endpoint"}, "route")
        return checked_route(value["model"] + "/" + value["endpoint"])
    except (OSError, Refused, TypeError, ValueError, RuntimeError) as exc:
        raise Refused("route") from exc


def markers(folder):
    enabled = set()
    for name in MARKERS:
        path = folder / name
        if path.exists() or path.is_symlink():
            require(private(path).st_size == 0, "marker")
            enabled.add(name)
    require("l3.enabled" not in enabled or "timeline.enabled" in enabled, "marker")
    return enabled


def check_target(target, route, flags):
    require(isinstance(target, dict) and set(target) == {"modelID", "route", "history", "l3"}, "target")
    model_id = target["modelID"]
    require(target["route"] == route and isinstance(model_id, str)
            and model_id.endswith("/" + route.split("/")[0]) and model_id.rpartition("/")[0].strip()
            and not any(ord(c) < 32 for c in model_id), "model")
    # Standalone had no activation date. A new-only grant cannot continue the old backlog.
    require(target["history"] is True, "history")
    require(target["l3"] is ("l3.enabled" in flags), "l3_scope")


def frozen(path):
    info = private(path)
    wal, shm, journal = (Path(str(path) + suffix) for suffix in ("-wal", "-shm", "-journal"))
    for sibling in (wal, shm, journal):
        require(not sibling.is_symlink(), "permissions")
    require(not journal.exists(), "journal")
    require(not wal.exists() or wal.stat().st_size == 0, "active_wal")
    return info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns


@contextmanager
def readonly(path):
    # A normal read-only WAL connection writes read marks in the SHM file.
    # Immutable mode avoids those writes, but is only safe on a frozen backup.
    before = frozen(path)
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro&immutable=1", uri=True)) as db:
        db.execute("pragma query_only=on")
        db.execute("pragma trusted_schema=off")
        db.execute("pragma temp_store=memory")
        db.execute("begin")
        db.execute("select count(*) from sqlite_master").fetchone()
        yield db
        require(before == frozen(path), "changed")


@contextmanager
def writer_lock(folder):
    private(folder, folder=True)
    require(not folder.parent.is_symlink(), "permissions")
    path = folder / "worker.lock"
    private(path)
    with path.open("rb") as stream:
        try:
            fcntl.flock(stream, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as exc:
            raise Refused("busy") from exc
        yield
        require(os.path.samestat(os.fstat(stream.fileno()), path.lstat()), "changed")


def fingerprints(db, tables):
    """Ordered, typed row hashes include answers, citations, timers and dependency edges."""
    result = {}
    for table, order in (TABLES | {"timeline_coverage": "id"}).items():
        if table not in tables:
            continue
        value = hashlib.sha256()
        for row in db.execute(f"select * from {table} order by {order}"):
            value.update(encode(row).encode() + b"\n")
        result[table] = value.hexdigest()
    return result


def scalar(db, query, *parameters):
    return db.execute(query, parameters).fetchone()[0]


def linked_history(answer, source, thread):
    """Verify persisted pointers and evidence only. Never infer that an original is still authorized."""
    try:
        if (answer["stream"] != "AI" or answer["agent"] != source or answer["id"] != thread[:16]
                or not answer["summary_refs"]):
            return False
        refs = set(answer["summary_refs"])
        for entry in answer["claims"] + answer["signals"]:
            if not entry["refs"]:
                return False
            refs.update(entry["refs"])
        if refs != answer["citations"].keys() or refs != answer["evidence"].keys():
            return False
        for ref in refs:
            citation = answer["citations"][ref]
            if (not re.fullmatch("[UA][1-9][0-9]*", ref) or not citation["id"]
                    or citation["role"] != ("user" if ref[0] == "U" else "assistant")
                    or citation["ptr"] != story_sources.digest(thread + "|" + citation["id"])
                    or datetime.fromisoformat(citation["at"]).tzinfo is None
                    or not answer["evidence"][ref].strip()):
                return False
    except (KeyError, TypeError, AttributeError, ValueError):
        return False
    return True


def l2(db, route, now, issues, quarantine):
    model = route.split("/")[0]
    recipe = digest([RECIPE, route])
    sessions, complete, empty = db.execute("""
        select count(*), count(*) filter(where n>0 and n=done), count(*) filter(where n=0)
        from (select s.id,count(p.id) n,count(p.answer) done
              from sessions s left join parts p using(id) group by s.id)
    """).fetchone()
    parts, ready, blocked, backoff, retry = db.execute("""
        select count(*),count(answer),count(*) filter(where answer is null and retry is null),
            count(*) filter(where answer is null and retry>?),
            count(*) filter(where answer is null and attempts>0 and retry is not null)
        from parts
    """, (now,)).fetchone()
    due = scalar(db, """select count(*) from parts p where p.answer is null and p.retry<=?
                and not exists(select 1 from dependencies d left join parts b
                    on b.id=d.id and b.fingerprint=d.child
                    where d.id=p.id and d.parent=p.fingerprint and b.answer is null)""", now)
    bad_recipe = scalar(db, """select count(*) from sessions where recipe!=?
                         or json_extract(reading,'$.model') is not ?""", recipe, model)
    if bad_recipe or scalar(db, "select count(*) from term_labels where model is not ?", model):
        issues.add("l2_recipe")
    collisions = scalar(db, "select count(*) from (select 1 from parts group by fingerprint having count(*)>1)")
    duplicates = scalar(db, "select count(*) from (select 1 from sessions group by item having count(*)>1)")
    if collisions or duplicates:
        issues.add("fingerprint_collision")
    history = check_history(db, model, recipe, issues, quarantine)
    check_merges(db, issues)
    return dict(sessions=sessions, complete=complete, empty=empty, pending=sessions-complete-empty,
                parts=parts, ready=ready, blocked=blocked, backoff=backoff, retry=retry, due=due,
                collisions=collisions, duplicate_items=duplicates, mismatch=bad_recipe, **history)


def check_history(db, model, recipe, issues, quarantine):
    # Before has_text was persisted, prepare() already bound the raw text
    # revision and extract() emitted references iff there was eligible text.
    legacy, inconsistent, empty_revision = 0, set(), digest([])
    for key, flag, revision, refs, has_parts in db.execute("""
        select s.id,json_extract(reading,'$.has_text'),json_extract(reading,'$.revision'),
               json_array_length(reading,'$.summary_refs'),exists(select 1 from parts p where p.id=s.id)
        from sessions s
    """):
        legacy += flag is None
        if (flag not in (None, has_parts) or not revision or (revision != empty_revision) != has_parts
                or refs is None or (refs > 0) != has_parts):
            inconsistent.add(key)
    reused = reused_empty = 0
    for key, item, source, reading, fingerprint, raw, n in db.execute("""
        select s.id,s.item,s.source,s.reading,p.fingerprint,p.answer,
               (select count(*) from parts q where q.id=p.id)
        from parts p join sessions s using(id) where json_extract(p.answer,'$.reused')=1
    """):
        reused += 1
        original, answer = json.loads(reading), json.loads(raw)
        revision = answer.get("revision")
        if (answer.get("model") != model or not isinstance(revision, str)
                or not re.fullmatch("[a-f0-9]{64}", revision)
                or n != 1 or digest([recipe, item, revision]) != fingerprint):
            issues.add("history")
            continue
        # A reviewed historical reading binds all original turns, even if
        # today's cleaned passages for that same session are empty.
        if (original.get("revision") == empty_revision and original.get("summary_refs") == []
                and original.get("has_text") in (None, False)):
            reused_empty += 1
            inconsistent.discard(key)
        if not linked_history(answer, source, original.get("thread")):
            quarantine.add(key)
    if inconsistent:
        issues.add("l2_parts")
    return dict(legacy=legacy, inconsistent=len(inconsistent), reused=reused, reused_empty=reused_empty,
                unverified=len(quarantine))


def check_merges(db, issues):
    edges = {}
    for key, parent, child in db.execute("select id,parent,child from dependencies"):
        edges.setdefault(key, set()).add((parent, child))
    rows = db.execute("select id,fingerprint,position from parts order by id,position")
    for key, group in groupby(rows, lambda row: row[0]):
        saved = {token: pos for _, token, pos in group}
        leaves = [token for token, pos in saved.items() if pos >= 0]
        expected = {token: n for n, token in enumerate(leaves)}
        links = set()
        for token, pos, children in merge_plan.plan(leaves):
            expected[token] = pos
            links.update((token, child) for child in children)
        if (saved != expected or links != edges.pop(key, set())
                or any(not re.fullmatch("[a-f0-9]{64}", token) for token in saved)):
            issues.add("merge_plan")
    if edges:
        issues.add("merge_plan")


def l3(db, route, now, issues, quarantine):
    """Mirror plan() stamp inputs without executing its INSERT, DELETE or UPDATE statements."""
    result = {}
    for stage in STAGES:
        table = "session_" + stage
        counts = {state: 0 for state in ("done", "pending", "history", "screened", "invalid")}
        for state, n in db.execute(f"select state,count(*) from {table} group by state"):
            require(state in counts, "l3_state")
            counts[state] = n
        total = sum(counts.values())
        backoff = scalar(db, f"select count(*) from {table} where state='pending' and retry>?", now)
        stale = {row[0] for row in db.execute(f"""
            select q.id from {table} q join sessions s using(id) where q.version<s.version
        """)}
        quarantine.update(stale)
        result[stage] = dict(counts, total=total, backoff=backoff, matched=0, matched_done=0, stale=len(stale))
    rows = db.execute("""
        select s.item,s.version,s.recipe,json_extract(s.reading,'$.thread'),t.data,a.answer,
               c.stamp,c.version,p.stamp,p.version,p.state,p.events,r.stamp,r.version,b.stamp,b.version,
               c.state,r.state,b.state
        from sessions s join timeline_inputs t on t.id=s.id and t.version=s.version and t.schema_version=?
        join parts a on a.id=s.id and a.position=case when exists
           (select 1 from parts q where q.id=s.id and q.position=-1) then -1 else 0 end
        left join session_changes c on c.id=s.id left join session_paths p on p.id=s.id
        left join session_structure r on r.id=s.id left join session_assignments b on b.id=s.id
        where a.answer is not null and not exists(select 1 from parts q where q.id=s.id and q.answer is null)
    """, (timeline.SCHEMA,))
    for row in rows:
        (item, version, recipe, thread, data, answer, change, cv, path, pv, state, raw,
         structure, sv, pair, bv, change_state, structure_state, pair_state) = row
        if cv == version and change == digest([changes.VERSION, route, recipe, data, answer]):
            result["changes"]["matched"] += 1
            result["changes"]["matched_done"] += change_state == "done"
        if pv != version or path != project_paths.compatible_stamp(
            path, route, item, version, recipe, thread, data, answer
        ):
            continue
        result["paths"]["matched"] += 1
        result["paths"]["matched_done"] += state == "done"
        if state not in ("done", "screened", "invalid"):
            continue
        basis = project_paths.structure_basis(raw)
        if sv == version and structure == digest([project_structure.VERSION, route, path, state, basis]):
            result["structure"]["matched"] += 1
            result["structure"]["matched_done"] += structure_state == "done"
        if bv == version and pair == digest([project_structure.PAIR_VERSION, route, path, state, basis]):
            result["assignments"]["matched"] += 1
            result["assignments"]["matched_done"] += pair_state == "done"
    for stage, counts in result.items():
        counts["mismatch"] = counts["total"] - counts["matched"] - counts["stale"]
        if counts["mismatch"]:
            issues.add(stage + "_stamp")
    return dict(result, quarantined_sessions=len(quarantine))


ARCHIVE_COLUMNS = {
    "kristal_items": {"account_domain", "user_id", "owner_app_id", "subtype", "kind", "item_id",
                      "version", "visibility", "updated_at", "external_id", "deleted_ms"},
    "kristal_permissions": {"user_id", "permission_id", "level", "scope", "item_ids", "updated_at"},
}


def metadata_only(action, table, column, database, trigger):
    if action == sqlite3.SQLITE_READ and column not in ARCHIVE_COLUMNS.get(table, ()):
        return sqlite3.SQLITE_DENY
    return sqlite3.SQLITE_OK


def archive_check(queue, support, archive, route, quarantine):
    """Apply the app reader's authorization and visibility rules to frozen metadata only."""
    require(archive.is_absolute() and not archive.is_symlink(), "archive")
    with readonly(support / "PersonOS.sqlite3") as app, readonly(archive / "kristal.db") as source:
        source.set_authorizer(metadata_only)
        disabled, origins = session_readings._registry(app)
        require("agents" not in disabled, "withdrawn")
        inventory = session_readings._inventory(source, disabled, origins)
        columns = {row[1] for row in source.execute("pragma table_info(kristal_items)")}
        tombstone = "deleted_ms" if "deleted_ms" in columns else "null"
        rows = source.execute(f"""select item_id,kind,{tombstone} from kristal_items
            where account_domain='default' and user_id='local' and owner_app_id='personos'
            and subtype='agent.session'""")
        items = {item: (kind, deleted) for item, kind, deleted in rows}
    current = session_readings.read_scope(queue, inventory, route)
    authority = current is not None and bool(scalar(
        queue, "select count(*) from authority where id=1 and access=?", inventory.access))
    counts = dict(matched=0, newer=0, older=0, deleted=0, tombstoned=0,
                  revoked=0, devices=0, identity=0, added=0)
    seen = set()
    for key, item, version, devices in queue.execute("select id,item,version,devices from sessions"):
        seen.add(item)
        live = inventory.versions.get(item)
        if live is None:
            counts["deleted"] += 1
            counts["tombstoned"] += int(item in items and items[item][1] is not None)
            quarantine.add(key)
            continue
        latest, visibility, _, external = live
        revoked = ("local-journal:" + key in disabled or "restore:" + key in disabled or
                   not (visibility == "app" or (current and visibility == "domain")))
        moved = json.loads(devices) != sorted(set(origins.get(key, ())))
        wrong = items[item][0] != "conversation" or external != "po-" + story_sources.digest(key)
        counts["newer"] += latest > version
        counts["older"] += latest < version
        counts["revoked"] += revoked
        counts["devices"] += moved
        counts["identity"] += wrong
        if not authority or latest != version or revoked or moved or wrong:
            quarantine.add(key)
        else:
            counts["matched"] += 1
    counts["added"] = len(inventory.versions.keys() - seen)
    return counts, authority


def inspect_queue(db, route, flags, *, target=False, support=None, archive=None):
    issues = set()
    require(list(db.execute("pragma integrity_check")) == [("ok",)], "integrity")
    tables = {row[0] for row in db.execute("select name from sqlite_master where type='table' and name not like 'sqlite_%'")}
    require(tables - {"timeline_coverage"} == TABLES.keys()
            and not scalar(db, "select count(*) from sqlite_master where type='trigger'"), "schema")
    if db.execute("pragma foreign_key_check").fetchone():
        issues.add("foreign_keys")
    now = time.time()
    quarantine = set()
    summary = l2(db, route, now, issues, quarantine)
    counts = dict(l2=summary, **l3(db, route, now, issues, quarantine))
    if any(counts[stage]["total"] for stage in STAGES) and "l3.enabled" not in flags:
        issues.add("l3_scope")
    authority = False
    if archive is not None:
        counts["archive"], authority = archive_check(db, support, archive, route, quarantine)
        counts["quarantined_sessions"] = len(quarantine)
    quarantined = bool(quarantine) or (archive is not None and not authority)
    checks = dict(route=True, target=target, archive=archive is not None, authority=authority,
                  integrity=True, timeline="timeline.enabled" in flags,
                  deliverable=target and authority and not (issues or quarantined or counts["archive"]["added"]),
                  l3="l3.enabled" in flags, foreign_keys="foreign_keys" not in issues)
    state = "quarantined" if quarantined else "ready" if checks["deliverable"] else "compatible"
    return dict(state="refused" if issues else state,
                issues=sorted(issues), checks=checks, counts=counts, fingerprints=fingerprints(db, tables))


def registry(support):
    with readonly(support / "PersonOS.sqlite3") as db:
        require(not scalar(db, """select count(*) from policy where key glob 'session_memory_*'
                                     and key!='session_memory_paused'"""), "managed")
        return dict(db.execute("select key,value from policy where key in ('agents','chat')"))


@contextmanager
def source_snapshot(support, target, archive=None):
    require(support.is_absolute() and not support.is_symlink(), "support")
    folder = support / QUEUE
    inputs = [support / "PersonOS.sqlite3"]
    if archive is not None:
        require(archive.is_absolute() and not archive.is_symlink(), "archive")
        inputs.append(archive / "kristal.db")
    with writer_lock(folder):
        before = [frozen(path) for path in inputs]
        route, flags, policy = legacy_route(support), markers(folder), registry(support)
        require(policy.get("agents") != "off", "withdrawn")
        if target is not None:
            check_target(target, route, flags)
        with readonly(folder / "reading.sqlite3") as db:
            report = inspect_queue(db, route, flags, target=target is not None, support=support, archive=archive)
            yield report, db, route, flags
        require((legacy_route(support), markers(folder), registry(support)) == (route, flags, policy), "changed")
        require([frozen(path) for path in inputs] == before, "changed")


def preflight(support, target=None, archive=None):
    with source_snapshot(support, target, archive) as (report, *_):
        return report


def write_private(path, content):
    with os.fdopen(os.open(path, os.O_WRONLY | os.O_EXCL | os.O_CREAT | os.O_NOFOLLOW, 0o600), "w") as stream:
        stream.write(encode(content))
        stream.flush()
        os.fsync(stream.fileno())


def stage(root, source, flags, policy):
    """Copy only the derived queue. Never copy the archive, app registry, credentials or executables."""
    root.mkdir(mode=0o700)
    folder = root / QUEUE
    folder.mkdir(mode=0o700, parents=True)
    for name in flags | {"worker.lock"}:
        (folder / name).touch(mode=0o600, exist_ok=False)
    queue = folder / "reading.sqlite3"
    queue.touch(mode=0o600, exist_ok=False)
    with closing(sqlite3.connect(queue)) as destination:
        source.backup(destination)
    registry_path = root / "PersonOS.sqlite3"
    registry_path.touch(mode=0o600, exist_ok=False)
    with closing(sqlite3.connect(registry_path)) as db, db:
        db.executescript("""
            create table policy(key text primary key, value text not null);
            create table audit(stamp real,channel text,action text,item text);
        """)
        db.executemany("insert into policy values(?,?)", policy.items())


def switch(root, name):
    """Both verified copies remain intact even if the atomic pointer change is interrupted."""
    link = root / "current"
    require(link.is_symlink() and os.readlink(link) == ("legacy" if name == "managed" else "managed"),
            "selection")
    pending = root / ("select-" + uuid4().hex)
    pending.symlink_to(name)
    os.replace(pending, link)


def verify_managed(root, route, flags, manifest):
    private(root, folder=True)
    require(not (root / BINDING / "current").is_symlink() and not (root / BINDING / "current").exists(),
            "managed")
    with readonly(root / "PersonOS.sqlite3") as db:
        settings = dict(db.execute("select key,value from policy order by key"))
        require(settings.get("session_memory_paused") == "on" and settings.get("chat") == "off"
                and digest(sorted(settings.items())) == manifest["policy"]
                and not scalar(db, "select count(*) from audit"), "authorization_changed")
    require(markers(root / QUEUE) == flags, "marker")
    with readonly(root / QUEUE / "reading.sqlite3") as db:
        report = inspect_queue(db, route, flags, target=True)
    require(not report["issues"] and report["fingerprints"] == manifest["fingerprints"], "copy_changed")
    return report


def simulate(support, sandbox, target, archive=None):
    require(target and sandbox.is_absolute() and not sandbox.exists() and not sandbox.is_symlink()
            and not sandbox.resolve().is_relative_to(support.resolve()), "sandbox")
    legacy, managed = sandbox / "legacy", sandbox / "managed"
    require(archive is None or not sandbox.resolve().is_relative_to(archive.resolve()), "sandbox")
    with source_snapshot(support, target, archive) as (original, source, route, flags):
        if original["issues"]:
            return original
        sandbox.mkdir(mode=0o700)
        stage(legacy, source, flags, {"chat": "off"})
        model, endpoint = route.split("/")
        release = legacy / BINDING / "release.rehearsal"
        (release / ROUTE.parent).mkdir(mode=0o700, parents=True)
        write_private(release / ROUTE, dict(model=model, endpoint=endpoint))
        (release.parent / "current").symlink_to(release.name)

    policy = dict(chat="off", session_memory_paused="on", session_memory_generation=str(uuid4()),
                  session_memory_route=route, session_memory_model_id=target["modelID"],
                  session_memory_since=str(time.time()), session_memory_l2="on",
                  session_memory_l3="on" if target["l3"] else "off", session_memory_history="on")
    with source_snapshot(legacy, target) as (backup, db, _, _):
        require(not backup["issues"] and backup["fingerprints"] == original["fingerprints"], "backup")
        (sandbox / "current").symlink_to("legacy")
        stage(managed, db, flags, policy)
        info = private(sandbox, folder=True)
        manifest = dict(format="session-rehearsal-1", directory=[info.st_dev, info.st_ino],
                        route=digest(route), policy=digest(sorted(policy.items())),
                        fingerprints=original["fingerprints"])
        with writer_lock(managed / QUEUE):
            verify_managed(managed, route, flags, manifest)
            write_private(sandbox / "rehearsal.json", manifest)
            switch(sandbox, "managed")
    return dict(original, state="paused")


def rollback(sandbox):
    require(sandbox.is_absolute(), "sandbox")
    info = private(sandbox, folder=True)
    manifest = descriptor(sandbox / "rehearsal.json")
    require(manifest.get("format") == "session-rehearsal-1"
            and manifest.get("directory") == [info.st_dev, info.st_ino], "sandbox")
    legacy, managed = sandbox / "legacy", sandbox / "managed"
    private(legacy, folder=True)
    private(managed, folder=True)
    with source_snapshot(legacy, None) as (backup, _, route, flags), writer_lock(managed / QUEUE):
        require(not backup["issues"] and backup["fingerprints"] == manifest["fingerprints"]
                and digest(route) == manifest["route"], "backup")
        verify_managed(managed, route, flags, manifest)
        switch(sandbox, "legacy")
    return dict(backup, state="rolled_back")


def main():
    os.umask(0o077)
    parser = Parser(description=__doc__, allow_abbrev=False)
    parser.add_argument("action", nargs="?", choices=("preflight", "simulate", "rollback"), default="preflight")
    parser.add_argument("--support", type=Path)
    parser.add_argument("--archive", type=Path)
    parser.add_argument("--sandbox", type=Path)
    parser.add_argument("--target-stdin", action="store_true")
    parser.add_argument("--confirm-simulation", action="store_true")
    try:
        args = parser.parse_args()
        if args.action == "rollback":
            require(args.sandbox and not (args.support or args.confirm_simulation or args.target_stdin
                                          or args.archive), "arguments")
            return rollback(args.sandbox)
        require(args.support, "arguments")
        target = None
        if args.target_stdin:
            line = sys.stdin.buffer.readline(4097)
            require(0 < len(line) <= 4096, "target")
            target = json.loads(line)
            require(isinstance(target, dict), "target")
        if args.action == "simulate":
            require(args.confirm_simulation and args.sandbox and target, "confirmation")
            return simulate(args.support, args.sandbox, target, args.archive)
        require(not (args.sandbox or args.confirm_simulation), "arguments")
        return preflight(args.support, target, args.archive)
    except Refused as exc:
        return dict(state="refused", issues=[exc.args[0]])
    except sqlite3.Error:
        return dict(state="refused", issues=["database"])
    except Exception:
        return dict(state="refused", issues=["unavailable"])


if __name__ == "__main__":
    reply = main()
    print(encode(reply))
    sys.exit(2 if reply["state"] == "refused" else 0)
