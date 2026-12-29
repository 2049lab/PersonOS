"""Durable local work queue for the owner Mac. See docs/session-memory.md."""

from __future__ import annotations

import argparse
import fcntl
import json
import os
import sqlite3
import sys
import tempfile
import time
import traceback
from concurrent.futures import FIRST_COMPLETED, ThreadPoolExecutor, wait
from contextlib import closing
from dataclasses import dataclass
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
LIB = ROOT / "Mac/Kristal"
sys.path[:0] = [str(HERE), str(LIB), str(ROOT / "Scripts/stream_stats")]

import features
import changes
import maas
import merge_plan
import previous
import retrieval
import story_sources
import timeline
from reading import PROMPT, analyze, digest, encode, extract, prepare, split, visible
from story_sources import readonly

SUPPORT = Path.home() / "Library/Application Support/PersonOS"
ARCHIVE = Path.home() / ".kristal"
FOLDER = SUPPORT / "TiMem/sessions"
CONCURRENCY = 16
RECIPE = digest(
    [
        PROMPT,
        maas.SYSTEM,
        (HERE / "reading.py").read_text(),
        (ROOT / "Scripts/stream_stats/local_inputs.py").read_text(),
        (LIB / "story_sources.py").read_text(),
    ]
)


class Changed(RuntimeError):
    """The snapshot is stale. Only a fresh pass may publish it."""


@dataclass
class Job:
    key: str
    digest: str
    group: list
    order: tuple
    attempts: int = 0


def open_db(folder):
    folder.mkdir(exist_ok=True, mode=0o700, parents=True)
    path = folder / "reading.sqlite3"
    if folder.is_symlink() or folder.stat().st_mode & 0o077 or path.is_symlink():
        raise PermissionError("Private session directory required")
    db = sqlite3.connect(path, timeout=5)
    db.executescript("""
        pragma journal_mode=WAL;
        pragma foreign_keys=ON;
        pragma secure_delete=ON;
        create table if not exists term_labels(hash text primary key,decision text,model text);
        create table if not exists features(source text primary key, stamp text not null, data text not null);
        create table if not exists service(id integer primary key, issue text, at real);
        create table if not exists authority(id integer primary key, access text);
        create table if not exists state(id integer primary key, stamp text, checked real);
        create table if not exists sessions(
            id text primary key, item text not null, version integer not null, recipe text not null,
            source text not null, devices text not null, at real not null, reading text not null);
        create table if not exists timeline_inputs(
            id text primary key references sessions on delete cascade, version integer not null,
            schema_version integer not null, data text not null);
        create table if not exists session_changes(
            id text primary key references sessions on delete cascade, stamp text not null,
            version integer not null,state text not null,events text not null,attempts integer not null,retry real not null);
        create table if not exists contributions(
            id text references sessions on delete cascade, day text not null, data text not null,
            primary key(id,day));
        create table if not exists parts(
            id text references sessions on delete cascade, fingerprint text not null,
            position integer not null, answer text, attempts integer default 0,
            retry real default 0, primary key(id,fingerprint));
        create table if not exists validation(
            id text not null,fingerprint text not null,reason text not null,primary key(id,fingerprint),
            foreign key(id,fingerprint) references parts(id,fingerprint) on delete cascade);
        create table if not exists dependencies(
            id text not null,parent text not null,child text not null,
            primary key(id,parent,child),
            foreign key(id,parent) references parts(id,fingerprint) on delete cascade);
        create view if not exists runnable as
            select p.* from parts p where p.answer is null and p.retry is not null
            and not exists(select 1 from dependencies d left join parts b
              on b.id=d.id and b.fingerprint=d.child
              where d.id=p.id and d.parent=p.fingerprint and b.answer is null);
        create index if not exists pending on parts(retry) where answer is null;
        create index if not exists by_date on sessions(at desc);
    """)
    return db


def due(db):
    return bool(
        db.execute(
            "select 1 from runnable where retry<=? limit 1", (time.time(),)
        ).fetchone()
    )


def fair(jobs):
    """Leave regular dispatch slots for old sessions while favoring current syncs."""
    recent = sorted(jobs, key=lambda j: (not j.attempts, j.order))
    oldest = iter(sorted(jobs, key=lambda j: (-j.order[2], j.order[3], j.order[1])))
    sent = set()
    result = []
    for job in recent:
        if len(result) % 4 == 3:
            other = next(
                (
                    candidate
                    for candidate in oldest
                    if (candidate.key, candidate.digest) not in sent
                ),
                None,
            )
            if other:
                sent.add((other.key, other.digest))
                result.append(other)
        if (job.key, job.digest) not in sent:
            sent.add((job.key, job.digest))
            result.append(job)
    return result


def bound(answer, group):
    """The full authorized passage is the evidence. Preserve native identity across merges."""
    if "summary_refs" not in group[0]:
        by_position = {(t["id"], t["offset"]): t["text"] for t in group}
        for ref, c in answer["citations"].items():
            quote = by_position[(c["id"], c["offset"])]
            answer["evidence"][ref] = quote
            c["length"] = len(quote)

    def supported(claim):
        if claim.get("basis") != "行为观察":
            return True
        return (
            len(
                {
                    answer["citations"][r]["id"]
                    for r in claim["refs"]
                    if r.startswith("U")
                }
            )
            >= 2
        )

    answer["claims"] = [c for c in answer["claims"] if supported(c)]
    used = set(answer["summary_refs"])
    for entry in answer["claims"] + answer["signals"]:
        used.update(entry["refs"])
    for field in ("citations", "evidence"):
        answer[field] = {k: v for k, v in answer[field].items() if k in used}
    return answer


def reconcile(
    db,
    items,
    origins,
    stamp,
    model,
    current,
    retained=(),
    access=None,
    history=None,
    *,
    for_timeline=False,
):
    """Only current versions survive a commit. Rebuild just the modified session's contributions."""
    recipe = digest([RECIPE, model])
    prior = {
        row[0]: row[1:]
        for row in db.execute("select id,item,version,recipe,devices from sessions")
    }
    pending = {
        row[0]
        for row in db.execute(
            "select distinct id from runnable where retry<=?",
            (time.time(),),
        )
    }
    upgrade = {
        key
        for (key,) in db.execute(
            "select id from sessions where json_extract(reading,'$.l1_fingerprint') is null"
        )
    }
    jobs, seen = [], set(retained)
    with db:
        for key in retained:
            names = encode(sorted(set(origins.get(key, []))))
            if prior[key][3] != names:
                db.execute("update sessions set devices=? where id=?", (names, key))
        for obj in items:
            if not visible(obj):
                continue
            meta = obj["metadata"]
            key = meta["id"]
            if key in seen:
                raise ValueError("Ambiguous session")
            seen.add(key)
            names = encode(sorted(set(origins.get(key, []))))
            mark = obj["item_id"], obj["version"], recipe
            adopted = previous.rebind(obj, history) if history else None
            same = key in prior and prior[key][:3] == mark
            if same:
                if prior[key][3] != names:
                    db.execute("update sessions set devices=? where id=?", (names, key))
                if key in upgrade:
                    db.execute(
                        "update sessions set reading=json_set(reading,'$.l1_fingerprint',?) where id=?",
                        (features.input_fingerprint(obj), key),
                    )
                    if not adopted:
                        saved = db.execute(
                            "select answer from parts where id=? and position=0", (key,)
                        ).fetchone()
                        if saved and saved[0] and json.loads(saved[0]).get("reused"):
                            continue
                elif not adopted and key not in pending:
                    continue
            daily, texts, at = prepare(obj)
            if not same:
                thread = story_sources._discovery_thread(
                    "PersonOS", obj["payload"], obj["external_id"]
                )
                raw = dict(
                    extract(texts),
                    thread=thread,
                    l1_fingerprint=features.input_fingerprint(obj),
                    revision=digest(texts),
                    model=model.split("/")[0],
                    date=min(daily, default=""),
                    count=sum(v["users"] for v in daily.values()),
                )
                db.execute(
                    """insert into sessions values(?,?,?,?,?,?,?,?) on conflict(id) do update set
                       item=excluded.item,version=excluded.version,recipe=excluded.recipe,source=excluded.source,
                       devices=excluded.devices,at=excluded.at,reading=excluded.reading""",
                    (key, *mark, meta["source"], names, at, encode(raw)),
                )
                if for_timeline:
                    timeline.capture(db, obj)
                db.execute("delete from contributions where id=?", (key,))
                db.executemany(
                    "insert into contributions values(?,?,?)",
                    [(key, d, encode(c)) for d, c in daily.items()],
                )
            if adopted:
                db.execute("delete from parts where id=?", (key,))
                db.execute(
                    "insert into parts(id,fingerprint,position,answer) values(?,?,0,?)",
                    (
                        key,
                        digest([recipe, obj["item_id"], adopted["revision"]]),
                        encode(adopted),
                    ),
                )
                continue
            keep = set()
            cached = {
                f: (a, r, attempts)
                for f, a, r, attempts in db.execute(
                    "select fingerprint,answer is not null,retry,attempts from parts where id=?",
                    (key,),
                )
            }
            tokens = []
            for n, group in enumerate(split(texts)):
                token = digest([recipe, obj["item_id"], group])
                keep.add(token)
                tokens.append(token)
                if not same:
                    db.execute(
                        """insert into parts(id,fingerprint,position) values(?,?,?)
                              on conflict(id,fingerprint) do update set position=excluded.position""",
                        (key, token, n),
                    )
                done, retry, attempts = cached.get(token, (False, 0, 0))
                if done and key in upgrade:
                    answer = db.execute(
                        "select answer from parts where id=? and fingerprint=?",
                        (key, token),
                    ).fetchone()[0]
                    db.execute(
                        "update parts set answer=? where id=? and fingerprint=?",
                        (encode(bound(json.loads(answer), group)), key, token),
                    )
                if not done and retry is not None and retry <= time.time():
                    jobs.append(
                        Job(
                            key,
                            token,
                            group,
                            (key not in origins, n, -at, key),
                            attempts,
                        )
                    )
            for merged, position, children in merge_plan.plan(tokens):
                keep.add(merged)
                db.execute(
                    """insert into parts(id,fingerprint,position) values(?,?,?)
                 on conflict(id,fingerprint) do update set position=excluded.position""",
                    (key, merged, position),
                )
                db.executemany(
                    "insert or ignore into dependencies values(?,?,?)",
                    [(key, merged, k) for k in children],
                )
                done, retry, attempts = cached.get(merged, (False, 0, 0))
                if all(cached.get(k, (False,))[0] for k in children):
                    if not done and retry is not None and retry <= time.time():
                        answers = dict(
                            db.execute(
                                "select fingerprint,answer from parts where id=?",
                                (key,),
                            )
                        )
                        jobs.append(
                            Job(
                                key,
                                merged,
                                [json.loads(answers[k]) for k in children],
                                (key not in origins, position, -at, key),
                                attempts,
                            )
                        )
            if not same or key in upgrade:
                db.executemany(
                    "delete from parts where id=? and fingerprint=?",
                    [(key, k) for k in cached.keys() - keep],
                )
        db.executemany(
            "delete from sessions where id=?", [(k,) for k in prior.keys() - seen]
        )
        if not current():
            raise Changed()
        db.execute(
            "delete from features where (source!='ai_all' and source not in (select distinct source from sessions)) or not exists(select 1 from sessions)"
        )
        if access == "paused":
            db.execute("delete from term_labels")
        for source in features.pending(db, access):
            db.execute("delete from features where source=?", (source,))
        if access is not None:
            db.execute("insert or replace into authority values(1,?)", (access,))
        db.execute("insert or replace into state values(1,?,?)", (stamp, time.time()))
    return fair(jobs)


def finish(db, job, model, current):
    answer = analyze(model.generate, job.group)
    return publish(db, job, answer, current)


def publish(db, job, answer, current):
    with db:
        if not current():
            return False
        if not db.execute(
            "select 1 from parts where id=? and fingerprint=? and answer is null",
            (job.key, job.digest),
        ).fetchone():
            return False
        answer = bound(answer, job.group)
        return (
            db.execute(
                """update parts set answer=?,retry=0 where id=? and fingerprint=?
                           and answer is null""",
                (encode(answer), job.key, job.digest),
            ).rowcount
            == 1
        )


def stats(db):
    total, empty, complete, parts, ready, retry = db.execute("""
        select count(*),coalesce(sum(n=0),0),coalesce(sum(n>0 and n=done),0),
               coalesce(sum(n),0),coalesce(sum(done),0),coalesce(sum(errors),0)
        from (select s.id,count(p.id) n,count(p.answer) done,
                     sum(p.answer is null and p.attempts>0 and p.retry is not null) errors
              from sessions s left join parts p using(id) group by s.id)
    """).fetchone()
    return dict(
        transport_waiting=db.execute(
            "select count(*) from parts where answer is null and attempts=0 and retry>?",
            (time.time(),),
        ).fetchone()[0],
        l1_sessions=total,
        l2_sessions=complete,
        reused=db.execute(
            "select count(*) from parts where json_extract(answer,'$.reused')=1"
        ).fetchone()[0],
        sessions=total,
        empty=empty,
        complete=complete,
        pending=total - complete - empty,
        parts=parts,
        ready=ready,
        retry=retry,
        blocked=db.execute(
            "select count(*) from parts where answer is null and retry is null"
        ).fetchone()[0],
        sources=dict(
            db.execute("select source,count(*) from sessions group by source")
        ),
    )


def days(db):
    fields = ("users", "replies", "eligible", "chars", "questions")
    columns = ",".join(f"coalesce(sum(json_extract(data,'$.{f}')),0)" for f in fields)
    rows = db.execute(
        f"select day,count(*),{columns} from contributions group by day order by day"
    )
    return [dict(zip(("day", "sessions", *fields), r)) for r in rows]


def lookup(db, key):
    row = db.execute(
        "select item,version,source,devices,reading from sessions where id=?", (key,)
    ).fetchone()
    if row is None:
        return None
    item, version, source, devices, raw = row
    original = json.loads(raw)
    thread = original.pop("thread")
    original.pop("l1_fingerprint", None)
    pieces = list(
        db.execute(
            "select position,answer from parts where id=? order by position", (key,)
        )
    )
    mode = "empty" if not pieces else "extract"
    result = original
    if pieces and all(a for _, a in pieces):
        result = json.loads(
            next(a for n, a in pieces if n == (-1 if len(pieces) > 1 else 0))
        )
        if result.get("reused"):
            mode = "reviewed_snapshot"
        else:
            mode = "maas"
            for c in result["citations"].values():
                c["ptr"] = story_sources.digest(thread + "|" + c["id"])
            result.update(
                version="l2-session-1",
                prompt=digest(PROMPT),
                filter=RECIPE,
                revision=original["revision"],
                parts=sum(n >= 0 for n, _ in pieces),
                model=original["model"],
                date=original["date"],
                count=original["count"],
            )
    return dict(
        result,
        id=thread[:16],
        key=key,
        agent=source,
        stream="AI",
        item=item,
        item_version=version,
        source=source,
        devices=json.loads(devices),
        mode=mode,
    )


def readings(db, initial, model, current):
    for session in selected(db, initial, model, current):
        row = lookup(db, session)
        if row["mode"] in ("reviewed_snapshot", "maas"):
            yield row


@dataclass
class Inventory:
    access: str
    devices: dict
    disabled: set
    versions: dict

    @property
    def stamp(self):
        return digest([RECIPE, self.access, self.devices, self.versions])

    def valid(self, item, later):
        return (
            self.access == later.access
            and item in self.versions
            and self.versions[item] == later.versions.get(item)
        )


def state(support, archive):
    registry = support / "PersonOS.sqlite3"
    source = archive / "kristal.db"
    if registry.is_symlink() or source.is_symlink() or archive.is_symlink():
        raise PermissionError("Unexpected source")
    with closing(readonly(registry)) as db:
        db.execute("begin")
        disabled = {
            v
            for (v,) in db.execute("""select key from policy where value='off'
                    and (key in ('agents','chat') or key glob 'restore:*' or key glob 'local-journal:*')""")
        }
        if "agents" in disabled:
            return Inventory("paused", {}, disabled, {})
        origins = {}
        if db.execute(
            "select 1 from sqlite_master where type='table' and name='studio_origins'"
        ).fetchone():
            for key, device in db.execute(
                "select item,device from studio_origins order by item,device"
            ):
                origins.setdefault(key, []).append(device)
    with closing(readonly(source)) as db:
        db.execute("begin")
        permissions = list(
            db.execute("""select permission_id,level,scope,item_ids,updated_at
                         from kristal_permissions where user_id='local' order by permission_id""")
        )
        versions = list(
            db.execute("""select item_id,version,visibility,updated_at,external_id from kristal_items
                         where account_domain='default' and user_id='local' and owner_app_id='personos'
                         and subtype='agent.session' order by item_id""")
        )
    return Inventory(
        digest([sorted(disabled), permissions]),
        origins,
        disabled,
        {row[0]: row[1:] for row in versions},
    )


def plan(db, inventory, model, full):
    """An opaque manifest scopes work. Only the SDK may release a body."""
    recipe = digest([RECIPE, model])
    pending = set()
    for order in (
        "max(p.attempts) desc,s.devices='[]',min(p.position),s.at desc,s.id limit 120",
        "s.at,s.id limit 40",
    ):
        pending.update(
            k
            for (k,) in db.execute(
                f"""
            select s.id from sessions s join runnable p using(id) where p.retry<=?
            group by s.id order by {order}""",
                (time.time(),),
            )
        )
    retain, skip = set(), set()
    if not full:
        for key, item, version, prior in db.execute(
            "select id,item,version,recipe from sessions"
        ):
            remote = inventory.versions.get(item)
            if (
                remote
                and remote[:2] == (version, "app")
                and prior == recipe
                and key not in pending
            ):
                retain.add(key)
                skip.add(item)
    return retain, [v[3] for k, v in inventory.versions.items() if k not in skip]


def snapshot(archive, disabled, required):
    if not required or "agents" in disabled:
        return
    from kristal import Kristal

    with tempfile.TemporaryDirectory() as tmp:
        # A copy made mid-write can inherit the source process's temporary lease.
        # Share the archive lock only while taking the SQLite snapshot.
        with (
            (archive / ".personos/.lock").open("rb") as lock,
            closing(readonly(archive / "kristal.db")) as src,
            closing(sqlite3.connect(Path(tmp) / "kristal.db")) as dst,
        ):
            fcntl.flock(lock, fcntl.LOCK_SH)
            src.backup(dst)
        with Kristal(
            app="personos",
            data_dir=tmp,
            storage="sqlite",
            pipeline="off",
            llm_provider="mock",
            log_level="ERROR",
        ) as k:
            for start in range(0, len(required), 100):
                response = k.items(
                    "local",
                    owner_app_ids=["personos"],
                    subtypes=["agent.session"],
                    external_ids=required[start : start + 100],
                    page_size=100,
                    purpose="本机会话统计和有出处的阅读",
                )
                if response["has_more"]:
                    raise Changed()
                for item in response["items"]:
                    if visible(item):
                        key = item["metadata"]["id"]
                        if (
                            "local-journal:" + key not in disabled
                            and "restore:" + key not in disabled
                        ):
                            yield item


def read_state(db):
    return next((s for (s,) in db.execute("select stamp from state where id=1")), None)


def tick(db, seconds, history=None):
    initial = state(SUPPORT, ARCHIVE)
    model = maas.version()
    generation = digest([initial.stamp, model])
    upgrade = bool(
        db.execute(
            "select 1 from sessions where json_extract(reading,'$.l1_fingerprint') is null limit 1"
        ).fetchone()
    )
    if (
        history is None
        and not upgrade
        and generation == read_state(db)
        and not features.pending(db, initial.access)
        and ("chat" in initial.disabled or not seconds or not model or not due(db))
    ):
        return
    full = (
        history is not None
        or upgrade
        or not db.execute(
            "select 1 from authority where access=?", (initial.access,)
        ).fetchone()
    )
    retain, required = plan(db, initial, model, full)
    items = snapshot(ARCHIVE, initial.disabled, required)

    def refresh():
        latest = state(SUPPORT, ARCHIVE)
        if initial.access != latest.access:
            return False
        # Keep unchanged parts across a concurrent edit. The manifest gate hides
        # outdated items and prevents dispatch. Removed or hidden sources are purged.
        if initial.stamp != latest.stamp:
            changed = [
                (item,)
                for item in initial.versions
                if item not in latest.versions
                or latest.versions[item][1] not in ("app", "domain")
            ]
            db.executemany("delete from sessions where item=?", changed)
        return True

    jobs = reconcile(
        db,
        items,
        initial.devices,
        generation,
        model,
        refresh,
        retain,
        initial.access,
        history,
        for_timeline=(FOLDER / "timeline.enabled").is_file(),
    )

    def aggregate(connection):
        features.refresh(
            connection,
            initial,
            lambda required: snapshot(ARCHIVE, initial.disabled, required),
            lambda: state(SUPPORT, ARCHIVE),
        )

    if not jobs or not seconds or "chat" in initial.disabled or not maas.available():
        aggregate(db)
        return
    if not features.pending(db, initial.access):
        return run_batch(db, jobs, initial, seconds)

    # The owner lock spans both stages. Use a separate transaction for the L1
    # cache and join before considering the next source revision.
    def compute():
        with closing(open_db(FOLDER)) as connection:
            aggregate(connection)

    with ThreadPoolExecutor(max_workers=1) as pool:
        background = pool.submit(compute)
        progress = run_batch(db, jobs, initial, seconds)
        background.result()
        return progress


def instructions(job, prompt):
    """On validation retry, narrow the summary without dropping or renumbering the evidence."""
    if not job.attempts:
        return prompt
    hint = (
        "上次结果未通过校验。请用中文概括一个最有证据的具体事项，保留已知结果或不确定性。"
        "不要写标识符、长数字、地址、联系方式、登录或认证信息。"
        "refs 必须逐字使用本次材料中的 U、A 编号，最多三个。"
        "仅一份结果，id 固定为 S，claims 最多两项，signals 最多一项。"
        "仅支持明确的自述或对象陈述。避免英文技术标识、数字串和身份信息。"
    )
    if job.attempts > 1:
        hint += "摘要限八十字。没有把握的陈述和问题用空数组。"
    revised = hint + "\n" + prompt
    return revised if len(revised) <= 24000 else prompt


def review(generate, group):
    """Validate the mandatory handoff first. Reuse one response when checking optional evidence."""
    optional = {}

    def summary_only(prompt):
        raw = json.loads(generate(prompt))
        if not isinstance(raw, dict):
            raise ValueError("Invalid reading")
        for field in ("claims", "signals"):
            entries = raw.get(field)
            if not isinstance(entries, list):
                raise ValueError("Invalid items")
            optional[field] = entries
            raw[field] = []
        return encode(raw)

    answer = analyze(summary_only, group)
    fields = {k: answer[k] for k in ("title", "summary", "summary_refs")}
    excluded = {}
    for field, entries in optional.items():
        for entry in entries[:3]:
            one = dict(fields, id="S", claims=[], signals=[])
            one[field] = [entry]
            try:
                checked = analyze(lambda _: encode(one), group)
            except ValueError:
                continue
            for verified in checked[field]:
                if verified not in answer[field]:
                    answer[field].append(verified)
                    for name in ("citations", "evidence"):
                        answer[name].update(checked[name])
        omitted = len(entries) - len(answer[field])
        if omitted:
            excluded[field] = omitted
    if excluded:
        answer["excluded"] = excluded
    return answer


def run_batch(db, jobs, initial, seconds):
    """Fan out bounded network I/O. Only the owning thread commits a checked result."""
    deadline = time.monotonic() + seconds
    items = dict(db.execute("select id,item from sessions"))

    def live(key):
        return key in items and initial.valid(items[key], state(SUPPORT, ARCHIVE))

    def request(job):
        def send(prompt):
            return client.generate(
                job.key,
                len(job.group),
                instructions(job, prompt),
                lambda: time.monotonic() < deadline and live(job.key),
            )

        return review(send, job.group)

    issue = None
    interruptions = 0
    malformed = 0
    completed = 0
    remaining = iter(job for job in jobs if job.key in items)
    with (
        maas.Batch(SUPPORT) as client,
        ThreadPoolExecutor(max_workers=CONCURRENCY) as pool,
    ):
        pending = {}
        while True:
            while (
                len(pending) < CONCURRENCY
                and time.monotonic() < deadline
                and not client.stopped.is_set()
            ):
                job = next(remaining, None)
                if job is None:
                    break
                pending[pool.submit(request, job)] = job
            if not pending:
                break
            done, _ = wait(pending, return_when=FIRST_COMPLETED)
            for task in done:
                job = pending.pop(task)
                try:
                    answer = task.result()
                except maas.Transient as exc:
                    # Limit total transport failures even when the endpoint goes offline mid-batch.
                    interruptions += 1
                    with db:
                        db.execute(
                            "update parts set retry=? where id=? and fingerprint=? and answer is null",
                            (time.time() + 180, job.key, job.digest),
                        )
                        db.execute(
                            "insert or replace into service values(3,?,?)",
                            (exc.args[0], time.time()),
                        )
                    if interruptions >= 3:
                        issue = "transport"
                        client.stopped.set()
                except maas.Unavailable as exc:
                    if exc.args:
                        reason = exc.args[0]
                        issue = (
                            str(reason)
                            if isinstance(reason, int)
                            or reason
                            in ("model_mismatch", "missing_model", "invalid_response")
                            else "provider"
                        )
                except ValueError as exc:
                    if isinstance(exc, maas.InvalidResponse):
                        malformed += 1
                        if malformed >= 3:
                            client.stopped.set()
                            issue = "invalid_response"
                    # Stop charging for the same invalid response after four attempts.
                    with db:
                        db.execute(
                            """update parts set attempts=attempts+1,
                          retry=case attempts when 0 then ?+15 when 1 then ?+45 when 2 then ?+90 end
                          where id=? and fingerprint=? and answer is null""",
                            (
                                time.time(),
                                time.time(),
                                time.time(),
                                job.key,
                                job.digest,
                            ),
                        )
                        reason = str(exc)
                        safe = {
                            "Unsafe or missing field",
                            "Invalid items",
                            "Citation outside input",
                            "Unsupported personal attribution",
                            "Oversized packet",
                            "Mismatched reading",
                            "Unrecognized reading domain",
                            "Incomplete model output",
                        }
                        db.execute(
                            "insert or replace into validation values(?,?,?)",
                            (
                                job.key,
                                job.digest,
                                reason if reason in safe else type(exc).__name__,
                            ),
                        )
                else:
                    malformed = 0
                    completed += publish(db, job, answer, lambda key=job.key: live(key))
    with db:
        if issue:
            db.execute(
                "insert or replace into service values(1,?,?)", (issue, time.time())
            )
        elif completed:
            db.execute("delete from service where id=1")
    return completed > 0 and not issue


def selected(db, inventory, model, current, key=None):
    """Omit edited sessions and stale device metadata while the next batch is pending."""
    match = digest([RECIPE, model])
    rows = db.execute(
        "select id,item,version,recipe,devices from sessions where (? is null or id=?) order by at desc,id",
        (key, key),
    )
    for sid, item, version, recipe, devices in rows:
        if not current:
            live = inventory.versions.get(item)
            if not live or live[:2] != (version, "app") or recipe != match:
                continue
            if json.loads(devices) != sorted(set(inventory.devices.get(sid, []))):
                continue
        yield sid


def query(db, action, key):
    initial = state(SUPPORT, ARCHIVE)
    stamp = initial.stamp
    if initial.access == "paused":
        return dict(state="paused")
    model = maas.version()
    expected = digest([stamp, model])
    db.execute("begin")
    try:
        current = expected == read_state(db)
        if not current:
            if not db.execute(
                "select 1 from authority where access=?", (initial.access,)
            ).fetchone():
                return dict(state="refreshing")
            if action in ("days", "features", "l1"):
                return dict(state="refreshing")
        if action == "l2":
            result = list(readings(db, initial, model, current))
        elif action == "l1":
            result = (
                features.report(db)
                if not features.pending(db, initial.access)
                else dict(state="refreshing")
            )
        elif action == "features":
            result = features.read(db, key)
        elif action == "days":
            result = days(db)
        elif action == "show":
            if not key:
                raise ValueError("Missing ID")
            if len(key) == 16:
                key = next(
                    (
                        k
                        for k, thread in db.execute(
                            "select id,json_extract(reading,'$.thread') from sessions"
                        )
                        if thread[:16] == key
                    ),
                    key,
                )
            result = (
                lookup(db, key)
                if next(selected(db, initial, model, current, key), None)
                else None
            )
        elif action == "search":
            term = sys.stdin.readline(512).strip().casefold()
            if not term:
                raise ValueError("Missing query")
            result = retrieval.search(readings(db, initial, model, current), term)
        else:
            result = dict(
                state="current" if current else "refreshing",
                checked=db.execute("select checked from state").fetchone()[0],
                last_transport_issue=next(
                    (
                        dict(kind=k, at=t)
                        for k, t in db.execute(
                            "select issue,at from service where id=3"
                        )
                    ),
                    None,
                ),
                last_worker_issue=next(
                    (
                        dict(kind=k, at=t)
                        for k, t in db.execute(
                            "select issue,at from service where id=2"
                        )
                    ),
                    None,
                ),
                last_service_issue=next(
                    (
                        dict(kind=k, at=t)
                        for k, t in db.execute(
                            "select issue,at from service where id=1"
                        )
                    ),
                    None,
                ),
                features_pending=len(features.pending(db, initial.access)),
                l3=changes.status(db),
                model=maas.private(maas.ROUTE)["model"],
                external_enabled="chat" not in initial.disabled,
                model_available=maas.available(),
                **stats(db),
            )
        if stamp != state(SUPPORT, ARCHIVE).stamp:
            raise Changed()
        return result
    finally:
        db.rollback()


def update_timeline(db, *, prepare_only=False):
    """The optional export is owned by the same writer as the session cache."""
    destination = FOLDER / "timeline.js"
    change_file = FOLDER / "changes.js"
    enabled = FOLDER / "l3.enabled"
    if (
        not enabled.is_file()
        or enabled.is_symlink()
        or not (FOLDER / "timeline.enabled").is_file()
    ):
        change_file.unlink(missing_ok=True)
        with db:
            db.execute("delete from session_changes")
    marker = FOLDER / "timeline.enabled"
    if not marker.is_file() or marker.is_symlink():
        destination.unlink(missing_ok=True)
        with db:
            db.execute("delete from timeline_inputs")
        return

    inventory = state(SUPPORT, ARCHIVE)
    allowed = db.execute(
        "select 1 from authority where access=?", (inventory.access,)
    ).fetchone()
    removed = any(
        item not in inventory.versions
        or inventory.versions[item][1] not in ("app", "domain")
        for (item,) in db.execute("select item from sessions")
    )
    if inventory.access == "paused" or not allowed or removed:
        if change_file.exists():
            change_file.unlink()
        if not timeline.fresh(destination, "paused"):
            timeline.write(
                destination,
                "paused",
                dict(sessions=[], terms=[], paused=True),
                lambda: True,
            )
        return
    if prepare_only:
        return

    scope = digest([inventory.stamp, maas.version()])
    if scope != read_state(db):
        return
    generation = timeline.stamp(db, scope)
    if timeline.fresh(destination, generation):
        return
    required = [inventory.versions[k][3] for k in timeline.missing(db)]
    timeline.publish(
        db,
        destination,
        generation,
        snapshot(ARCHIVE, inventory.disabled, required),
        lookup,
        lambda: marker.is_file() and inventory.stamp == state(SUPPORT, ARCHIVE).stamp,
    )


def update_changes(db, *, backfill=False):
    """Publish only AI judgments whose original is still allowed and current."""
    enabled = FOLDER / "l3.enabled"

    def active():
        return all(
            p.is_file() and not p.is_symlink()
            for p in (enabled, FOLDER / "timeline.enabled")
        )

    if not active():
        return
    inventory = state(SUPPORT, ARCHIVE)
    if (
        inventory.access == "paused"
        or not db.execute(
            "select 1 from authority where access=?", (inventory.access,)
        ).fetchone()
    ):
        return
    model = maas.version()
    recipe = digest([RECIPE, model])
    valid_items = {
        item: version
        for item, version in db.execute(
            "select item,version from sessions where recipe=?", (recipe,)
        )
    }

    def live(item):
        data = inventory.versions.get(item)
        return (
            active()
            and data
            and data[0] == valid_items.get(item)
            and data[1] in ("app", "domain")
            and inventory.valid(item, state(SUPPORT, ARCHIVE))
        )

    if "chat" not in inventory.disabled and maas.available():
        with maas.Batch(SUPPORT, stage="L3") as client:
            changes.refresh(
                db,
                lookup,
                model,
                live,
                client.generate,
                limit=450 if backfill else 80,
                seconds=270 if backfill else 60,
            )
    else:
        changes.refresh(db, lookup, model, live, None)
    last = state(SUPPORT, ARCHIVE)
    if last.access != inventory.access or not active():
        return
    allowed = set(selected(db, last, model, False))
    report = changes.report(db, allowed)
    destination = FOLDER / "changes.js"
    generation = digest(report)
    if timeline.fresh(destination, generation):
        return
    report.update(updated=time.time(), model=model.split("/")[0])
    timeline.write(
        destination,
        generation,
        report,
        lambda: active() and last.stamp == state(SUPPORT, ARCHIVE).stamp,
        variable="personosChanges",
    )


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "action",
        choices=(
            "run",
            "index",
            "status",
            "features",
            "days",
            "search",
            "show",
            "l1",
            "l2",
            "adopt",
            "l3",
        ),
    )
    parser.add_argument("key", nargs="?")
    parser.add_argument("--labels", type=Path)
    args = parser.parse_args()
    with closing(open_db(FOLDER)) as db:
        if args.action in ("run", "index", "adopt", "l3"):
            with (FOLDER / "worker.lock").open("a") as lock:
                try:
                    flags = 0 if args.action == "adopt" else fcntl.LOCK_NB
                    fcntl.flock(lock, fcntl.LOCK_EX | flags)
                except BlockingIOError:
                    print(encode(dict(state="busy")))
                    return
                # Re-read the manifest between bursts while draining the initial backlog.
                # When idle or throttled, yield immediately to the login agent's timer.
                try:
                    history = None
                    if args.action == "adopt":
                        if state(SUPPORT, ARCHIVE).access == "paused":
                            raise PermissionError("AI sessions paused")
                        model = maas.private(maas.ROUTE)["model"]
                        history = previous.load(args.key, model)
                        previous.labels(db, args.labels, model)
                    update_timeline(db, prepare_only=True)
                    if args.action != "l3":
                        for _ in range(5):
                            if not tick(db, 90 if args.action == "run" else 0, history):
                                break
                        update_timeline(db)
                    if args.action in ("run", "l3"):
                        update_changes(db, backfill=args.action == "l3")
                except Changed:
                    raise
                except Exception as exc:
                    # Keep only fault location and type. Never save a prompt, key, or exception message.
                    frame = traceback.extract_tb(exc.__traceback__)[-1]
                    name = getattr(exc, "sqlite_errorname", type(exc).__name__)
                    issue = f"{name} {Path(frame.filename).name}:{frame.lineno}"
                    with db:
                        db.execute(
                            "insert or replace into service values(2,?,?)",
                            (issue, time.time()),
                        )
                    raise
        result = query(db, args.action, args.key)
        if args.action == "l2" and isinstance(result, list):
            for row in result:
                print(encode(row))
        else:
            print(encode(result))


if __name__ == "__main__":
    try:
        main()
    except Changed:
        print(encode(dict(state="refreshing")))
    except Exception as exc:  # noqa: BLE001
        # Only the category is safe for a login job's log.
        print(encode(dict(state="failed", issue=type(exc).__name__)), file=sys.stderr)
        raise SystemExit(1)
