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
from dataclasses import dataclass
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
        return data["recipe"], data["prompt"]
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
        return recipe, digest(PROMPT)
    finally:
        sys.path[:] = search


RECIPE, PROMPT_HASH = _recipe()


def digest(value):
    # Keep reading.py byte-for-byte stable. Its source is part of the recipe.
    return story_sources.digest(json.dumps(value, ensure_ascii=False, separators=(",", ":"), allow_nan=False))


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


def read_state(db):
    return next((s for (s,) in db.execute("select stamp from state where id=1")), None)


def read_scope(db, inventory, model):
    """A partial refresh can expose unchanged sessions only under the same grants."""
    if inventory.access == "paused":
        return None
    if digest([inventory.stamp, model]) == read_state(db):
        return True
    if db.execute("select 1 from authority where access=?", (inventory.access,)).fetchone():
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


def _project(key, item, version, _recipe, devices, source, raw, leaves, answer):
    result = original = json.loads(raw)
    thread = original.pop("thread")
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
                filter=RECIPE,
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


def readings(db, initial, model, current):
    match = digest([RECIPE, model])
    for record in _sessions(db):
        if _eligible(initial, current, match, *record[:5]):
            row = _project(*record)
            if _complete(row):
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


_last: _Stamp | None = None


class ReadingChanged(Exception):
    """A concurrent refresh is not an authoritative empty inventory."""


def _read(support, archive, *, include_rows):
    global _last
    path = support / "TiMem/sessions/reading.sqlite3"
    for _ in range(2):
        before = _generation(support, archive, path)
        cached = None if include_rows else _last
        if cached and before == cached.files:
            return cached.value, []
        model = before[1]
        inventory = state(support, archive)
        if inventory.access == "paused" or not inventory.versions:
            return "", []
        scope = inventory.stamp
        rows = []
        if cached and before[:3] == cached.files[:3] and scope == cached.scope:
            # An audit or unrelated original changed without changing the
            # manifest. Reuse only the digest of the unchanged L2 database.
            result = cached.value
        else:
            with closing(readonly(path)) as db:
                db.execute("begin")
                current = read_scope(db, inventory, model)
                if current is None:
                    return "", []
                rows = list(readings(db, inventory, model, current))
            # L3, retries and heartbeats do not change the public stamp.
            result = digest([scope, model, rows]) if rows else ""
        if before == _generation(support, archive, path):
            _last = _Stamp(before, scope, result)
            return result, rows if include_rows else []
    raise ReadingChanged("Reading sources changed during enumeration")


def _checked(support, archive, *, include_rows):
    try:
        return _read(support, archive, include_rows=include_rows)
    except ReadingChanged:
        if include_rows:
            raise
        return "", []
    except (OSError, sqlite3.Error, ValueError, TypeError, KeyError, AttributeError, RuntimeError):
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
    print(json.dumps(dict(recipe=RECIPE, prompt=PROMPT_HASH)))
