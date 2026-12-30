"""Read only completed L2 sessions already authorized by the local worker.

The standalone worker and the desktop share the same manifest, eligibility
rules and L2 projection. Only the source tree builds the recipe. A signed
application reads its bundled fingerprints and never loads installed code.
"""

from __future__ import annotations

import json
import os
import re
import sqlite3
import stat as filemode
import sys
from contextlib import closing
from dataclasses import dataclass, replace
from datetime import datetime
from pathlib import Path

LIB = Path(__file__).resolve().parent
if __name__ == "__main__":
    sys.path.insert(0, str(LIB))

import story_sources
from story_sources import readonly


def _recipe():
    manifest = LIB / "session_recipe.json"
    if manifest.is_file():
        data = json.loads(manifest.read_bytes())
        return data["recipe"], data["prompt"], data.get("compatibility", {})
    if LIB.parent.name != "Mac":
        raise FileNotFoundError("Missing bundled session recipe")

    # The checkout and standalone worker have these exact sibling modules.
    # Never search the user's runtime directory from the packaged app.
    scripts = LIB.parents[1] / "Scripts"
    here = scripts / "session_memory"
    search = sys.path[:]
    try:
        sys.path[:0] = [str(here), str(scripts / "stream_stats")]
        from maas import SYSTEM
        from reading import PROMPT, digest

        recipe = digest([
            PROMPT, SYSTEM, (here / "reading.py").read_text(),
            (scripts / "stream_stats/local_inputs.py").read_text(),
            (LIB / "story_sources.py").read_text(),
        ])
        reviews = LIB / "session_recipe_compatibility.json"
        return recipe, digest(PROMPT), json.loads(reviews.read_bytes()) if reviews.is_file() else {}
    finally:
        sys.path[:] = search


RECIPE, PROMPT_HASH, COMPATIBILITY = _recipe()


def digest(value):
    # Keep reading.py byte-for-byte stable. Its source is part of the recipe.
    return story_sources.digest(json.dumps(value, ensure_ascii=False, separators=(",", ":"), allow_nan=False))


def _reviewed_producers():
    """Accept only direct, audited L2 search projections from the signed manifest."""
    config = COMPATIBILITY
    if not isinstance(config, dict) or type(config.get("version")) is not int or config["version"] != 1:
        return {}
    entries = config.get("reviews")
    if not isinstance(entries, list):
        return {}
    producers = {}
    for row in entries:
        if not isinstance(row, dict) or row.get("consumer") != RECIPE or row.get("prompt") != PROMPT_HASH:
            continue
        fields = ("producer", "consumer", "prompt", "producer_commit", "consumer_commit", "thread_namespace", "reason")
        if not all(isinstance(row.get(k), str) and row[k].strip() for k in fields):
            return {}
        if not all(re.fullmatch("[a-f0-9]{64}", row[k]) for k in fields[:3]):
            return {}
        if not all(re.fullmatch("[a-f0-9]{40}", row[k]) for k in fields[3:5]):
            return {}
        producer = row["producer"]
        if producer in producers or producer == RECIPE:
            return {}
        producers[producer] = row["thread_namespace"]
    return producers


@dataclass
class Inventory:
    access: str
    devices: dict
    disabled: set
    versions: dict
    # Only the search snapshot verifies original source labels. Timeline consumers
    # must never reinterpret archived date buckets or historical review records.
    verified_origins: dict | None = None
    archived: bool = False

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
        disabled, origins = _registry(db)
    if "agents" in disabled:
        return Inventory("paused", {}, disabled, {})
    with closing(readonly(source)) as db:
        db.execute("begin")
        return _inventory(db, disabled, origins)


def _registry(db):
    disabled = {
        v
        for (v,) in db.execute("""select key from policy where value='off'
                and (key in ('agents','chat') or key glob 'restore:*' or key glob 'local-journal:*')""")
    }
    if "agents" in disabled:
        return disabled, {}
    origins = {}
    if db.execute(
        "select 1 from sqlite_master where type='table' and name='studio_origins'"
    ).fetchone():
        for key, device in db.execute(
            "select item,device from studio_origins order by item,device"
        ):
            origins.setdefault(key, []).append(device)
    return disabled, origins


def _origin_column(db):
    """Check deletion and origin alongside versions in the same source scan."""
    columns = {r[1] for r in db.execute("pragma table_info(kristal_items)")}
    if "metadata" not in columns:
        return ""
    live = "and deleted_ms is null" if "deleted_ms" in columns else ""
    return f""", case when visibility='app' {live} then
        json_extract(metadata,'$.id','$.source','$.channel','$.kind') end"""


def _inventory(db, disabled, origins, *, readings=None, archived=False):
    permissions = list(
        db.execute("""select permission_id,level,scope,item_ids,updated_at
                     from kristal_permissions where user_id='local' order by permission_id""")
    )
    access = digest([sorted(disabled), permissions])
    field = ""
    if archived and readings.execute("select 1 from authority where access=?", (access,)).fetchone():
        field = _origin_column(db)
    rows = db.execute(f"""select item_id,version,visibility,updated_at,external_id {field}
                     from kristal_items where account_domain='default' and user_id='local'
                     and owner_app_id='personos' and subtype='agent.session' order by item_id""")
    if not field:
        return Inventory(access, origins, disabled, {r[0]: r[1:] for r in rows}, archived=archived)
    # Keep labels encoded for the scope digest. Parse only the authorized
    # completed rows that actually need projecting, never on a routine audit.
    versions, labels = {}, {}
    for row in rows:
        versions[row[0]] = row[1:5]
        if row[5]:
            labels[row[0]] = row[5]
    return Inventory(access, origins, disabled, versions, labels, archived)


def read_state(db):
    return next((s for (s,) in db.execute("select stamp from state where id=1")), None)


def read_scope(db, inventory, model):
    """A partial refresh can expose unchanged sessions only under the same grants."""
    if inventory.access == "paused":
        return None
    return _scope(db, inventory.access, digest([inventory.stamp, model]))


def _scope(db, access, expected):
    if expected == read_state(db):
        return True
    if db.execute("select 1 from authority where access=?", (access,)).fetchone():
        return False
    return None


def _eligible(inventory, current, match, sid, item, version, recipe, devices):
    live = inventory.versions.get(item)
    return (
        live is not None
        and live[0] == version
        and (live[1] == "app" or (current and live[1] == "domain"))
        and recipe == match
        and "local-journal:" + sid not in inventory.disabled
        and "restore:" + sid not in inventory.disabled
        and json.loads(devices) == sorted(set(inventory.devices.get(sid, [])))
    )


def selected(db, inventory, model, current, key=None):
    """Omit edited sessions and stale device metadata while the next batch is pending."""
    match = digest([RECIPE, model])
    rows = db.execute(
        "select id,item,version,recipe,devices from sessions where (? is null or id=?) order by at desc,id",
        (key, key),
    )
    for row in rows:
        if _eligible(inventory, current, match, *row):
            yield row[0]


def _sessions(db, key=None):
    """Read just the final answer. Never expose an intermediate merge as L2."""
    subset = "where id=:key" if key is not None else ""
    select = "where s.id=:key" if key is not None else "where p.answer is not null"
    return db.execute(
        f"""with counts as (
                select id,count(*) as total,count(nullif(answer,'')) as done,sum(position>=0) as leaves
                from parts {subset} group by id
            )
            select s.id,s.item,s.version,s.recipe,s.devices,s.source,s.reading,c.leaves,p.answer
            from sessions s left join counts c on c.id=s.id
            left join parts p on p.id=s.id and c.done=c.total
                and p.position=case when c.total=1 then 0 else -1 end
            {select} order by s.at desc,s.id""",
        {"key": key},
    )


def _project(key, item, version, _recipe, devices, source, raw, leaves, answer, *, producer=RECIPE, expected=None):
    result = original = json.loads(raw)
    thread = original.pop("thread")
    if expected is not None and thread != expected:
        return None
    original.pop("l1_fingerprint", None)
    mode = "empty" if not leaves else "extract"
    if answer:
        result = json.loads(answer)
        if result.get("reused"):
            mode = "reviewed_snapshot"
        else:
            mode = "maas"
            for c in result["citations"].values():
                c["ptr"] = story_sources.digest(thread + "|" + c["id"])
            result.update(
                version="l2-session-1",
                prompt=PROMPT_HASH,
                filter=producer,
                revision=original["revision"],
                parts=leaves,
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


def lookup(db, key):
    row = _sessions(db, key).fetchone()
    return _project(*row) if row else None


def _compatible(row, model, origin):
    """An old reviewed export may have no exact offsets. It requires its own rebinding."""
    if (not origin or json.loads(origin) != [row["key"], row["source"], "agents", "conversation"]
            or row["mode"] != "maas"
            or row["model"] != model.split("/")[0] or not row.get("parts")
            or not re.fullmatch("[a-f0-9]{64}", row.get("revision", ""))):
        return False
    for ref, c in row["citations"].items():
        if (datetime.fromisoformat(c["at"]).utcoffset() is None or type(c.get("offset")) is not int
                or c["offset"] < 0 or type(c.get("length")) is not int
                or not c["length"] or c["length"] != len(row["evidence"][ref])):
            return False
    return True


def readings(db, initial, model, current):
    """Only the search projection can opt into compatibility with archived producers."""
    match = digest([RECIPE, model])
    origins = getattr(initial, "verified_origins", None)
    older = {digest([p, model]): (p, ns) for p, ns in _reviewed_producers().items()} if origins else {}
    records = db if isinstance(db, tuple) else _sessions(db)
    for record in records:
        if record[3] == match:
            if _eligible(initial, current, match, *record[:5]):
                row = _project(*record)
                if _complete(row):
                    yield row
            continue
        if record[3] not in older or not _eligible(initial, False, record[3], *record[:5]):
            continue
        producer, namespace = older[record[3]]
        external = initial.versions[record[1]][3]
        if not isinstance(external, str) or not external:
            continue
        thread = story_sources._discovery_thread(namespace, {}, external)
        row = _project(*record, producer=producer, expected=thread)
        if row and _complete(row) and _compatible(row, model, origins.get(row["item"])):
            row.pop("date", None)
            yield row


def _model(support):
    # install.sh atomically replaces the "current" symlink inside this directory.
    root = support / "Runtime/session-memory"
    current = (root / "current").resolve(strict=True)
    if root.is_symlink() or root.parent.is_symlink() or current.parent != root.resolve():
        raise PermissionError("Unexpected session release")
    path = current / "Scripts/session_memory/route.json"
    if path.parent.is_symlink() or path.parent.parent.is_symlink():
        raise PermissionError("Unexpected route path")
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as stream:
        info = os.fstat(stream.fileno())
        if (
            not filemode.S_ISREG(info.st_mode) or info.st_mode & 0o077
            or info.st_uid != os.getuid() or info.st_nlink != 1 or info.st_size > 4096
        ):
            raise PermissionError("Expected a private session route")
        route = json.load(stream)
    if not re.fullmatch(r"[a-zA-Z0-9_.-]{1,96}", route["model"]) or not re.fullmatch(
        r"[a-f0-9]{64}", route["endpoint"]
    ):
        raise ValueError("Invalid session route")
    return route["model"] + "/" + route["endpoint"]


def _files(path):
    """A writer can update the WAL without touching the main database."""
    def identity(file, optional=False):
        try:
            info = file.lstat()
        except FileNotFoundError:
            if optional:
                return None
            raise
        if not filemode.S_ISREG(info.st_mode) or info.st_uid != os.getuid():
            raise PermissionError("Unexpected session database")
        return info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns

    if Path(str(path) + "-shm").is_symlink():
        raise PermissionError("Unexpected session journal")
    return (identity(path), identity(Path(str(path) + "-wal"), True))


def _generation(support, archive, path):
    folder = path.parent
    if (
        support.is_symlink() or archive.is_symlink() or folder.is_symlink()
        or folder.parent.is_symlink() or folder.stat().st_mode & 0o077
    ):
        raise PermissionError("Expected a private session directory")
    return (
        RECIPE, _model(support), _files(path),
        _files(support / "PersonOS.sqlite3"), _files(archive / "kristal.db"),
    )


def _complete(row):
    """A legacy or malformed row must not make unsupported citations searchable."""
    def text(obj, *keys):
        return all(isinstance(obj.get(k), str) and obj[k] for k in keys)

    if not text(row, "key", "item", "id", "title", "summary"):
        return False
    if not all(isinstance(row.get(k), list) for k in ("summary_refs", "claims", "signals")):
        return False
    if not all(isinstance(row.get(k), dict) for k in ("citations", "evidence")):
        return False
    groups = [row["summary_refs"]]
    for field, keys in (("claims", ("about", "text")), ("signals", ("question", "why"))):
        for entry in row[field]:
            if not isinstance(entry, dict) or not text(entry, *keys):
                return False
            groups.append(entry.get("refs"))
    if not all(isinstance(refs, list) and refs for refs in groups):
        return False
    refs = {key for group in groups for key in group}
    if refs != row["citations"].keys() or refs != row["evidence"].keys():
        return False
    for key, citation in row["citations"].items():
        if (
            not isinstance(row["evidence"][key], str)
            or not text(citation, "id", "at")
            or citation.get("role") not in ("user", "assistant")
        ):
            return False
        try:
            datetime.fromisoformat(citation["at"])
        except ValueError:
            return False
    return True


@dataclass(frozen=True)
class _Stamp:
    # Only immutable revision markers. No text, citations or database handles.
    files: tuple
    scope: str
    value: str
    registry: str
    archived: bool


_last: _Stamp | None = None


class ReadingChanged(Exception):
    """A concurrent refresh is not an authoritative empty inventory."""


def _identities(generation):
    """Open SQLite handles can be reused across commits, never across file replacements."""
    return tuple(file and file[:2] for database in generation[2:5] for file in database)


def _has_archived(db, model):
    """This is a property of a reading database generation, never an authorization."""
    return any(db.execute("select 1 from sessions where recipe=? limit 1", (digest([p, model]),)).fetchone()
               for p in _reviewed_producers())


def _capture(support, archive, path, before, cached):
    """Return verified scope and SQL rows. A None row set reuses only the cached stamp."""
    with (
        closing(readonly(path)) as db,
        closing(readonly(support / "PersonOS.sqlite3")) as app,
        closing(readonly(archive / "kristal.db")) as source,
    ):
        for _ in range(3):
            with db:
                with app, source:
                    # BEGIN alone is deferred. All three snapshots must be pinned
                    # between two identical generations before any rows are used.
                    for connection in (db, app, source):
                        connection.execute("begin")
                        connection.execute("select 1 from sqlite_master limit 1").fetchone()
                    observed = _generation(support, archive, path)
                    if before != observed:
                        if _identities(before) != _identities(observed):
                            return None
                        # A commit raced connection setup. End all three transactions
                        # and retry on the same, now open databases.
                        before = observed
                        continue
                    disabled, origins = _registry(app)
                    if "agents" in disabled:
                        return before, None, "", None, ()
                    # Only registry writes can be ignored after checking the
                    # effective switches and devices. Even one archive WAL
                    # write requires fresh permissions, versions and labels.
                    # Paused generations have no registry proof or reading inventory.
                    same_readings = cached and cached.registry and before[:3] == cached.files[:3]
                    if (same_readings and before[4] == cached.files[4]
                            and digest([sorted(disabled), origins]) == cached.registry):
                        return before, None, cached.scope, None, None
                    archived = cached.archived if same_readings else _has_archived(db, before[1])
                    inventory = _inventory(source, disabled, origins, readings=db, archived=archived)
                scope = inventory.stamp
                expected = digest([scope, before[1]])
                if inventory.verified_origins:
                    scope = digest([scope, inventory.verified_origins])
                if same_readings and scope == cached.scope:
                    return before, inventory, scope, None, None
                if not inventory.versions:
                    return before, inventory, scope, None, ()
                current = _scope(db, inventory.access, expected)
                records = tuple(_sessions(db)) if current is not None else ()
                return before, inventory, scope, current, records
    return None


def _read(support, archive, *, include_rows):
    global _last
    path = support / "TiMem/sessions/reading.sqlite3"
    previous = None
    for _ in range(3):
        before = _generation(support, archive, path)
        cached = None if include_rows else _last
        if cached and before == cached.files:
            return cached.value, []
        captured = _capture(support, archive, path, before, cached)
        if captured is None:
            continue
        before, inventory, scope, current, records = captured
        model = before[1]
        inputs = scope, model, current, records
        if records is None:
            # Revalidate unrelated audit writes without keeping any session text in memory.
            if before != _generation(support, archive, path):
                continue
            _last = replace(cached, files=before)
            return cached.value, []
        elif previous and inputs == previous[0]:
            # A second verified snapshot proves all inputs to this projection still match.
            result, rows = previous[1:]
        else:
            rows = list(readings(records, inventory, model, current)) if records else []
            result = digest([scope, model, rows]) if rows else ""
            if before != _generation(support, archive, path):
                previous = inputs, result, rows
                continue
        registry = digest([sorted(inventory.disabled), inventory.devices]) if inventory else ""
        _last = _Stamp(before, scope, result, registry, bool(inventory and inventory.archived))
        return result, rows if include_rows else []
    raise ReadingChanged("Reading sources changed during enumeration")


def _checked(support, archive, *, include_rows):
    try:
        return _read(support, archive, include_rows=include_rows)
    except sqlite3.Error as error:
        # The system Python before 3.11 only exposes SQLite's error message.
        code = getattr(error, "sqlite_errorcode", None)
        if code is None:
            busy = str(error).startswith(("database is locked", "database table is locked", "database schema is locked"))
        else:
            busy = code & 0xff in (sqlite3.SQLITE_BUSY, sqlite3.SQLITE_LOCKED)
        if busy:
            raise ReadingChanged("Session database is busy") from error
        return "", []
    except (OSError, ValueError, TypeError, KeyError, AttributeError, RuntimeError):
        # Missing installations, unsupported schemas and revoked sources all
        # withdraw previous results. Never log private data or reuse a stale index.
        return "", []


def snapshot(support: Path, archive: Path) -> tuple[str, list[dict]]:
    """Return the current complete readings and the stamp that authorizes them."""
    return _checked(support, archive, include_rows=True)


def stamp(support: Path, archive: Path) -> str:
    """Revalidate immediately before serving any result from a cached index."""
    return _checked(support, archive, include_rows=False)[0]


if __name__ == "__main__":
    print(json.dumps(dict(recipe=RECIPE, prompt=PROMPT_HASH, compatibility=COMPATIBILITY)))
