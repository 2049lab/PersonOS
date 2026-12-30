"""Local, day-level counts over current non-agent originals. See docs/source-activity.md."""
from __future__ import annotations

import fcntl
import json
import os
import re
import sqlite3
import stat
from collections import Counter, defaultdict
from contextlib import closing, contextmanager
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo

import search_sources as sources
import story_sources
from archive import RevisionChanged
from session_readings import _files, digest
from story_sources import APP, USER, readonly

FORMAT = "source-activity-1"
ZONE = ZoneInfo("Asia/Shanghai")
CLASSES = ("owner", "participant", "unknown", "quoted", "material")
_QUOTE = re.compile(
    r"""[:"“”‘’「」『』：]|(?:^|\n)\s*(?:[>＞│┃|]|-{2,}|={2,}|@|转发|引用|回复|原文|摘录|"""
    r"""forwarded\b|from:|re:|quote\b)|(?:说|写道|表示|转述|回复|said|wrote)\s*[:：]|"""
    r"""<\s*(?:blockquote|quote)\b|\[(?:引用|转发|聊天记录|合并转发|回复|quote)\b""", re.I
)


@dataclass(frozen=True)
class Entry:
    name: str
    folder: Path
    item: str
    version: int
    category: str
    fingerprint: str
    external: str
    thread: str = ""

    @property
    def key(self):
        return digest([self.name, self.folder.parent.name if self.name != "PersonOS" else "", self.item])


def _sayver(support):
    """A disconnected account or disabled transcript channel is not a fallback library."""
    folder = support / "SayverSync"
    path = folder / "progress.sqlite3"
    if folder.is_symlink() or not path.is_file():
        return None
    _files(path)
    with closing(readonly(path)) as db:
        settings = {k: json.loads(v) for k, v in db.execute(
            "SELECT name,value FROM jobs WHERE name IN ('account','disabled','mcp_capabilities')")}
    account = settings.get("account")
    disabled = settings.get("disabled")
    info = settings.get("mcp_capabilities") or {}
    if (isinstance(account, str) and re.fullmatch("[0-9a-f]{64}", account)
            and isinstance(disabled, list) and not {"recording", "transcript"}.intersection(disabled)
            and "transcripts:read" in info.get("scopes", []) and "recordings" in info.get("records", [])
            and {"list_days", "read_records", "read_transcript"} <= set(info.get("tools", []))):
        return account


def _local(support, archive):
    # Never open the session reading ledger. This manifest contains metadata, not bodies.
    current = sources.snapshot(support, archive, readings=False)
    for key, meta in current.metadata.items():
        channel, kind = meta["channel"], meta["kind"]
        if channel in ("manual", "files") and kind == "audio":
            category = "voice"
        elif (channel, kind) in {("manual", "journal"), ("files", "file")} and meta["subtype"] in ("note", "doc"):
            category = "document"
        else:
            continue
        yield Entry("PersonOS", archive, key, meta["version"], category, current.raw_items[key],
                    sources.external_key(meta["id"]))


def _connected(name, folder, allowed):
    """Use Kristal's item decision on a metadata-only catalog before SDK batch reads."""
    category, kind, subtype = {
        "Hi": ("chat", "conversation", "chat.im"),
        "REDoc": ("document", "document", "doc"),
        "Sayver": ("voice", "conversation", "transcript.ambient"),
    }[name]
    path = folder / "kristal.db"
    _files(path)
    with closing(readonly(path)) as db:
        db.execute("begin")
        app, grants = sources._permissions(db)
        if not app or app[-1] != "active":
            return
        context = sources.ReadContext(sources.App(*app[:4], json.loads(app[4] or "[]"), *app[5:]))
        permissions = [sources.PermissionRecord(*g[:9], json.loads(g[9]) if g[9] else None, g[10]) for g in grants]
        policies = {g[0]: digest(g) for g in grants}
        columns = {r[1] for r in db.execute("PRAGMA table_info(kristal_items)")}
        live = "AND deleted_ms IS NULL" if "deleted_ms" in columns else ""
        final = ("AND json_extract(metadata,'$.is_final')=1 AND json_extract(metadata,'$.record_type')='transcript'"
                 if name == "Sayver" else "")
        db.row_factory = sqlite3.Row
        for row in db.execute(f"""
            SELECT item_id,account_domain,user_id,owner_app_id,kind,subtype,external_id,schema_version,
                   kind_version,visibility,visibility_source,created_at,updated_at,occurred_at,version,thread_id
            FROM kristal_items WHERE account_domain=? AND user_id=? AND owner_app_id=?
                AND kind=? AND subtype=? AND visibility IN ('app','domain') {live} {final} ORDER BY item_id
        """, (sources.DOMAIN, USER, APP, kind, subtype)):
            if allowed is not None and row["thread_id" if name == "Hi" else "external_id"] not in allowed:
                continue
            item = sources.ItemRecord(**dict(row), payload={})
            decision, setting = sources.judge_item(item, permissions, context)
            if decision is sources.Decision.ALLOW:
                policy = policies[setting.permission_id] if setting else None
                yield Entry(name, folder, item.item_id, item.version, category,
                            digest([tuple(row), policy]), item.external_id, item.thread_id)


def _generation(path):
    main, wal = _files(path)
    # SQLite's first read can create an empty WAL in a previously closed archive.
    return main, wal if wal and wal[2] else None


def _access(support):
    """Check connector leases between SDK batches without revisiting any bodies."""
    policy = support / "PersonOS.sqlite3"
    if not policy.is_file():
        return ()
    files = _files(policy)
    with closing(readonly(policy)) as db:
        paused = db.execute("SELECT value FROM policy WHERE key='session_memory_paused'").fetchone()
    values = [sources._policy(support, files), paused, _sayver(support)]
    for name in ("Hi", "REDoc"):
        root = support / name
        if root.is_symlink() or (root / "connected").is_symlink():
            raise PermissionError("Unexpected source marker")
        folder = story_sources.connected(root)
        if folder and folder.is_symlink():
            raise PermissionError("Unexpected account")
        path = folder / "progress.sqlite3" if folder else None
        values.append((folder, _generation(path) if path and path.is_file() else None))
    return tuple(values)


def _catalog(support, archive):
    registry = support / "PersonOS.sqlite3"
    if not registry.is_file():
        return True, {}, {}
    _files(registry)
    with closing(readonly(registry)) as db:
        paused = bool(db.execute("SELECT 1 FROM policy WHERE key='session_memory_paused' AND value='on'").fetchone())
    account = _sayver(support)
    current, versions = {}, {}
    for name, folder, allowed in story_sources.libraries(support, archive, include_collections=False):
        if name == "Sayver" and folder.parent.name != account:
            continue
        if name not in ("PersonOS", "Hi", "REDoc", "Sayver") or not (folder / "kristal.db").is_file():
            continue
        if folder.is_symlink() or (name != "PersonOS" and (folder.parent.is_symlink() or folder.parent.parent.is_symlink())):
            raise PermissionError("Unexpected library location")
        versions[folder] = _generation(folder / "kristal.db")
        entries = _local(support, folder) if name == "PersonOS" else _connected(name, folder, allowed)
        for entry in entries:
            key = entry.key
            if key in current:
                raise RevisionChanged("Ambiguous source")
            current[key] = entry
    return paused, current, versions


def _day(value):
    if isinstance(value, str):
        try:
            stamp = datetime.fromisoformat(value.replace("Z", "+00:00"))
            if stamp.tzinfo:
                return stamp.astimezone(ZONE).date().isoformat()
        except (ValueError, OverflowError):
            return None


def _chat_role(message, account, text):
    # Only a plain, direct statement with two matching identity signals can count.
    metadata = message["content"][1:]
    references = {"quote", "quoted", "reply_to", "forward", "ref_id", "refId", "reference"}
    if (_QUOTE.search(text) or references.intersection(message) or references.intersection(message["content"][0])
            or any(isinstance(b.get("data"), dict) and set(b["data"]) - {"seq", "topic"} for b in metadata)):
        return "quoted"
    identity = message.get("sender")
    sender = identity.get("id") if isinstance(identity, dict) else None
    if message.get("role") == "participant" and sender and sender != account:
        return "participant"
    if (str(message.get("message_type")) in ("1", "text", "plainText")
            and all(b.get("type") == "json" and isinstance(b.get("data"), dict) for b in metadata)
            and story_sources._owner_message(message, account, False) == text):
        return "owner"
    return "unknown"


def _counts(entry, item):
    if (item.get("withheld") or item.get("owner_app_id") != APP or item.get("visibility") not in ("app", "domain")
            or item.get("item_id") != entry.item or item.get("version") != entry.version
            or item.get("external_id") != entry.external or entry.thread and item.get("thread_id") != entry.thread):
        raise RevisionChanged("Original changed")
    expected = {"Hi": "hi", "REDoc": "redoc", "Sayver": "x.personos.sayver"}.get(entry.name)
    if expected and (item.get("source") or {}).get("origin") != expected:
        raise RevisionChanged("Unexpected origin")
    payload = item["payload"]
    rows = defaultdict(Counter)
    if entry.name in ("Hi", "Sayver"):
        messages = payload.get("messages", [])
        ids = Counter(m.get("id") for m in messages)
        account = entry.folder.parent.name[:32]
        for message in messages:
            blocks = message.get("content") or []
            key, at = message.get("id"), message.get("at")
            if (message.get("withheld") or ids[key] != 1 or message.get("role") not in ("user", "participant")
                    or any(b.get("withheld") for b in blocks)):
                continue
            text = story_sources._authored_text(blocks, key, at)
            if text and (day := _day(at)):
                role = _chat_role(message, account, text) if entry.name == "Hi" else "unknown"
                rows[day][role] += 1
    elif day := _day(item.get("occurred_at")):
        if not any(b.get("withheld") for b in payload.get("content", [])):
            rows[day]["unknown" if entry.category == "voice" else "material"] += 1
    return rows


@contextmanager
def _cache(support):
    if (not support.is_absolute() or ".." in support.parts or support.is_symlink()
            or support.stat().st_uid != os.getuid()):
        raise PermissionError("Unexpected activity library")
    root = support / "TiMem"
    root.mkdir(mode=0o700, exist_ok=True)
    if root.is_symlink() or root.stat().st_uid != os.getuid():
        raise PermissionError("Unexpected activity root")
    path = root / "source-activity.sqlite3"
    flags = os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW | os.O_NONBLOCK
    with os.fdopen(os.open(root / "source-activity.lock", flags, 0o600), "r+b") as lock:
        info = os.fstat(lock.fileno())
        if (not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or info.st_uid != os.getuid()
                or info.st_mode & 0o077 or any(Path(str(path) + s).is_symlink() for s in ("-journal", "-wal", "-shm"))):
            raise PermissionError("Unexpected activity cache")
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        with os.fdopen(os.open(path, flags, 0o600), "r+b") as file:
            info = os.fstat(file.fileno())
            if (not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or info.st_uid != os.getuid()
                    or info.st_mode & 0o077):
                raise PermissionError("Unexpected activity file")
        with closing(sqlite3.connect(path, timeout=0.25)) as db:
            db.executescript("""
                PRAGMA trusted_schema=OFF;
                PRAGMA foreign_keys=ON;
                PRAGMA secure_delete=ON;
                CREATE TABLE IF NOT EXISTS originals(
                    id TEXT PRIMARY KEY, fingerprint TEXT NOT NULL, category TEXT NOT NULL);
                CREATE TABLE IF NOT EXISTS counts(
                    id TEXT REFERENCES originals ON DELETE CASCADE, day TEXT,
                    owner INTEGER, participant INTEGER, unknown INTEGER, quoted INTEGER, material INTEGER,
                    PRIMARY KEY(id,day));
            """)
            yield db


def _prune(db, current):
    previous = dict(db.execute("SELECT id,fingerprint FROM originals"))
    kept = {k for k, v in previous.items() if k in current and v == digest([FORMAT, current[k].fingerprint])}
    with db:
        db.executemany("DELETE FROM originals WHERE id=?", ((k,) for k in previous.keys() - kept))
    return kept, len(previous) - len(kept)


def _extract(entries, check):
    batches = defaultdict(list)
    for entry in entries:
        batches[entry.folder].append(entry)
    for folder, values in batches.items():
        check()
        with sources._reader(folder) as reader:
            for start in range(0, len(values), sources.BATCH):
                batch = values[start:start + sources.BATCH]
                check()
                originals = sources._read(folder, [r.item for r in batch], reader)
                check()
                for row, item in zip(batch, originals, strict=True):
                    yield row, _counts(row, item)


def _report(db, total, processed, reused, removed):
    kinds = dict(db.execute("SELECT category,count(*) FROM originals GROUP BY category"))
    completed = sum(kinds.values())
    stats = dict(total=total, completed=completed, pending=total - completed,
                 processed=processed, reused=reused, removed=removed)
    stats.update({k: kinds.get(k, 0) for k in ("chat", "voice", "document")})
    days, *values = db.execute("SELECT count(distinct day),sum(owner),sum(participant),sum(unknown),"
                               "sum(quoted),sum(material) FROM counts").fetchone()
    stats.update({key: value or 0 for key, value in zip(CLASSES, values, strict=True)})
    stats["days"] = days
    return {"status": "partial" if completed < total else "ready", "stats": stats}


def sync(support: Path, archive: Path, *, limit: int = 64):
    """Revoke before reading. Status-only calls (limit=0) never open an SDK reader."""
    if type(limit) is not int or not 0 <= limit <= 64:
        raise ValueError("Invalid activity budget")
    with _cache(support) as db:
        access = _access(support)

        def check():
            if access != _access(support):
                raise RevisionChanged("Activity scope changed")

        paused, current, originals = _catalog(support, archive)
        kept, removed = _prune(db, current)
        if paused:
            return {"status": "paused"}
        budget = Counter()
        selected = []
        for key, entry in current.items():
            if key not in kept and budget[entry.name] < limit:
                selected.append(entry)
                budget[entry.name] += 1
        try:
            pending = list(_extract(selected, check))
            # The SDK can add audit rows. Compare the logical catalog, then guard
            # that version while committing and before returning even warm totals.
            if pending:
                paused, latest, originals = _catalog(support, archive)
                if paused or latest != current:
                    raise RevisionChanged("Activity inputs changed")
            with db:
                for entry, days in pending:
                    db.execute("INSERT INTO originals VALUES(?,?,?)",
                               (entry.key, digest([FORMAT, entry.fingerprint]), entry.category))
                    db.executemany("INSERT INTO counts VALUES(?,?,?,?,?,?,?)",
                                   ((entry.key, day, *(counts[k] for k in CLASSES)) for day, counts in days.items()))
                result = _report(db, len(current), len(pending), len(kept), removed)
                check()
                if any(_generation(folder / "kristal.db") != value for folder, value in originals.items()):
                    raise RevisionChanged("Activity source changed")
            return result
        except (RevisionChanged, FileNotFoundError):
            # Do not wait for the next scheduled pass to withdraw old counts.
            _access(support)
            paused, latest, _ = _catalog(support, archive)
            _prune(db, latest)
            return {"status": "paused" if paused else "changed"}
