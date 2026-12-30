"""Incremental, authorized inputs for local retrieval. See docs/search-sources.md."""

from __future__ import annotations

import fcntl
import json
import os
import stat
import sqlite3
import time
from collections import deque
from contextlib import closing, contextmanager
from dataclasses import dataclass, field
from functools import lru_cache, partial
from inspect import signature
from pathlib import Path
from typing import Iterable, Iterator

from kristal.api.capture.items import ItemsGetRequest
from kristal.api.common import Access, Caller
from kristal.domain.access.reading import Decision, ReadContext, judge_item
from kristal.domain.models import App, ItemRecord, PermissionRecord
from kristal.starter.config import Settings
from kristal.starter.infra import build_infra
from kristal.starter.runtime import build_runtime

from archive import APP, USER, RevisionChanged, key as external_key, web_turns
import session_readings
from session_readings import digest
import story_sources

DOMAIN = "default"
CHANNELS = ("manual", "browser", "files", "agents")
AGENT_SOURCES = {
    "Codex": "codex", "Claude Code": "claude", "ChatGPT": "chatgpt", "Gemini CLI": "gemini",
    "OpenCode": "opencode", "OpenClaw": "openclaw", "DeepSeek Harness": "dsh", "Kimi CLI": "kimi",
    "Hermes": "hermes",
}
WEB_SOURCES = {"Claude": "claude", "ChatGPT": "chatgpt", "Gemini": "gemini"}
SOURCES = frozenset(CHANNELS) | {"wechat"} | set(AGENT_SOURCES.values())
BATCH = 32
CHARS = 768
CHUNKS = 64
FORMAT = "local-original-1"


def matches_source(meta, source):
    channel = meta["channel"]
    if source == channel:
        return True
    if meta["kind"] != "conversation":
        return False
    names = AGENT_SOURCES if channel == "agents" else WEB_SOURCES if channel == "browser" else {}
    return names.get(meta.get("source")) == source


class InputsChanging(RevisionChanged):
    """Concurrent writes prevented verification of the current source snapshot."""


class _LocalSettings(Settings):
    """The owner archive is a local SQLite store, independent of shell and development settings."""

    @classmethod
    def settings_customise_sources(cls, settings_cls, init_settings, **unused):
        return (init_settings,)


@lru_cache(maxsize=1)
def _policy(support, generation):
    with closing(story_sources.readonly(support / "PersonOS.sqlite3")) as db:
        db.execute("begin")
        disabled = story_sources._paused_inputs(db)
        disabled.update(k for k, in db.execute("select key from policy where value='off' and key glob 'restore:*'"))
        return frozenset(disabled)


def _permissions(db):
    app = db.execute("""select app_id,name,owner,account_domain,read_scopes,trust,status from kristal_apps
                        where app_id=? and account_domain=?""", (APP, DOMAIN)).fetchone()
    grants = db.execute("""select permission_id,account_domain,user_id,owner_app_id,grantee_app_id,level,
                                  set_by,updated_at,scope,item_ids,session_id
                           from kristal_permissions where account_domain=? and user_id=? order by permission_id""",
                        (DOMAIN, USER)).fetchall()
    return app, grants


def _guard(disabled, app, grants):
    # The archive's lease and .personos/revision change on duplicate writes too.
    return digest([FORMAT, sorted(disabled), app, grants])


def _current_guard(support, db, generation):
    with db:
        db.execute("begin")
        return _guard(_policy(support, generation[0]), *_permissions(db))


@dataclass(frozen=True)
class _Catalog:
    guard: str
    stamp: str
    metadata: dict
    fingerprints: dict
    has_sessions: bool = False


@lru_cache(maxsize=1)
def _catalog(root, disabled, generation):
    """Apply Kristal's own item-level decision to a payload-free owner catalog."""
    with closing(story_sources.readonly(root / "kristal.db")) as db:
        db.execute("begin")
        app, grants = _permissions(db)
        guard = _guard(disabled, app, grants)
        if not app or app[-1] != "active":
            return _Catalog(guard, guard, {}, {})
        # Older Kristal archives predate pending-deletion tombstones.
        columns = {r[1] for r in db.execute("pragma table_info(kristal_items)")}
        live = "and deleted_ms is null" if "deleted_ms" in columns else ""
        db.row_factory = sqlite3.Row
        rows = tuple(db.execute(f"""
            select item_id,account_domain,user_id,owner_app_id,kind,subtype,external_id,schema_version,
                   kind_version,visibility,visibility_source,created_at,updated_at,occurred_at,version,
                   json_extract(metadata,'$.id') as id, json_extract(metadata,'$.channel') as channel,
                   json_extract(metadata,'$.kind') as original_kind,
                   case when json_extract(metadata,'$.kind')='conversation'
                        then json_extract(metadata,'$.source') end as source_name
            from kristal_items where account_domain=? and user_id=? and owner_app_id=?
              {live} and visibility in ('app','domain') order by item_id
        """, (DOMAIN, USER, APP)))
    return _select(disabled, guard, app, tuple(grants), rows)


@lru_cache(maxsize=1)
def _select(disabled, guard, app, grants, rows):
    # The SDK logs audited reads to the same database. A new WAL generation
    # requires new lightweight rows, but identical rows need no new decisions.
    metadata, fingerprints, seen = {}, {}, set()
    context = ReadContext(App(*app[:4], json.loads(app[4] or "[]"), *app[5:]))
    permissions = [PermissionRecord(*p[:9], json.loads(p[9]) if p[9] else None, p[10]) for p in grants]
    policies = {p[0]: digest(p) for p in grants}
    for row in rows:
        fields = dict(row)
        key, channel, kind = fields.pop("id"), fields.pop("channel"), fields.pop("original_kind")
        if (not key or not kind or channel not in CHANNELS or channel in disabled
                or "restore:" + key in disabled or "local-journal:" + key in disabled):
            continue
        source = fields.pop("source_name")
        item = ItemRecord(**fields, payload={})
        decision, setting = judge_item(item, permissions, context)
        if decision is not Decision.ALLOW or item.external_id != external_key(key):
            continue
        if key in seen:
            raise RevisionChanged("Ambiguous PersonOS original")
        seen.add(key)
        metadata[item.item_id] = dict(id=key, channel=channel, kind=kind, subtype=item.subtype, version=item.version)
        if kind == "conversation":
            metadata[item.item_id]["source"] = source
        policy = policies[setting.permission_id] if setting else None
        # A source label only narrows a request. Keep existing vector fingerprints
        # stable. Its persistently stored value is bound to the original version.
        fingerprints[item.item_id] = digest([FORMAT, tuple(row)[:-1], policy])
    sessions = any(m["subtype"] == "agent.session" for m in metadata.values())
    return _Catalog(guard, digest([guard, fingerprints]), metadata, fingerprints, sessions)


def _files(support, root):
    if support.is_symlink() or root.is_symlink() or (root / ".personos").is_symlink():
        raise PermissionError("Unexpected archive location")
    return (session_readings._files(support / "PersonOS.sqlite3"),
            session_readings._files(root / "kristal.db"))


@contextmanager
def _lease(root, *, write):
    """Coordinate a short catalog read with archive.py and SDK audit writes."""
    lock = root / ".personos/.lock"
    if root.is_symlink() or lock.parent.is_symlink() or lock.is_symlink():
        raise PermissionError("Unexpected archive coordination folder")
    if not write and not lock.exists():
        yield
        return
    if write:
        lock.parent.mkdir(mode=0o700, exist_ok=True)
    flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
    operation = fcntl.LOCK_EX if write else fcntl.LOCK_SH
    with os.fdopen(os.open(lock, flags | (os.O_CREAT if write else 0), 0o600), "rb") as handle:
        info = os.fstat(handle.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid():
            raise PermissionError("Unexpected archive lock")
        end = time.monotonic() + 2
        while True:
            try:
                fcntl.flock(handle, operation | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.monotonic() >= end:
                    raise RevisionChanged("Archive is busy") from None
                time.sleep(0.005)
        yield


def _view(support, root, enabled, *, rows):
    with _lease(root, write=False):
        try:
            return _inspect(support, root, enabled, rows)
        except session_readings.ReadingChanged as exc:
            raise InputsChanging("Reading input is changing") from exc


def _inspect(support, root, enabled, rows):
    for _ in range(2):
        try:
            files = _files(support, root)
        except FileNotFoundError:
            return "", _Catalog("", "", {}, {}), []
        disabled = _policy(support, files[0])
        catalog = _catalog(root, disabled, files[1])
        version, l2 = "", []
        if enabled and catalog.has_sessions:
            if rows:
                version, l2 = session_readings.snapshot(support, root)
            else:
                version = session_readings.stamp(support, root)
        after = _files(support, root)
        if files[1] != after[1]:
            continue
        if files[0] != after[0]:
            # Routine audits share the policy database. A concurrent audit
            # need not restart a full scan if the actual approvals still match.
            if disabled != _policy(support, after[0]):
                continue
            if enabled and catalog.has_sessions and version != session_readings.stamp(support, root):
                continue
        return digest([catalog.stamp, version]), catalog, l2
    raise InputsChanging("Originals changed during enumeration")


def _combined(version, generations):
    return digest([version, generations]) if any(generations) else version


def stamp(support: Path, archive: Path, sources=(), *, readings: bool = True) -> str:
    """Compare this value again before publishing a generation or serving hits."""
    version = _view(support, archive, readings, rows=False)[0]
    return _combined(version, [source.stamp(support) for source in sources])


def snapshot(support: Path, archive: Path, sources=(), previous: Snapshot | None = None, *,
             readings: bool = True) -> Snapshot:
    version, catalog, rows = _view(support, archive, readings, rows=True)
    items = catalog.fingerprints.copy()
    approved = {}
    for reading in rows:
        item = reading["item"]
        meta = catalog.metadata.get(item)
        if (meta and meta["channel"] == "agents" and meta["subtype"] == "agent.session"
                and meta["id"] == reading["key"] and meta["version"] == reading["item_version"]):
            if item in approved:
                raise RevisionChanged("Ambiguous session reading")
            approved[item] = reading
            items[item] = digest([items[item], reading])
    generations = [source.stamp(support) for source in sources]
    view = Snapshot(_combined(version, generations), items, catalog.fingerprints.copy(),
                    {k: v.copy() for k, v in catalog.metadata.items()}, approved, support, archive,
                    readings, catalog.guard, sources, tuple(generations))
    if (previous and sources and previous._support == support and previous._root == archive
            and previous._sources == sources and previous._generations == view._generations):
        view.reuse_local(previous)
    else:
        for source, generation in zip(sources, generations):
            if generation:
                view.extend(source.rows(support))
    view._check()
    return view


@dataclass
class Snapshot:
    stamp: str
    items: dict[str, str]
    raw_items: dict[str, str]
    metadata: dict[str, dict]
    readings: dict[str, dict]
    _support: Path
    _root: Path
    _enabled: bool
    _guard: str
    _sources: tuple = ()
    _generations: tuple = ()
    local: dict[str, dict] = field(default_factory=dict)
    by_kind: dict[str, set[str]] = field(default_factory=dict)

    def reuse_local(self, previous):
        """An unrelated archive edit does not require reading every message again."""
        if not self.items.keys().isdisjoint(previous.local):
            raise RevisionChanged("Ambiguous local evidence")
        self.local = previous.local
        self.by_kind = previous.by_kind
        for item in self.local:
            self.items[item] = self.raw_items[item] = previous.raw_items[item]
            self.metadata[item] = previous.metadata[item]

    def extend(self, rows):
        for row in rows:
            item, kind = row["item"], row["kind"]
            if item in self.items or kind not in ("photo", "video", "wechat"):
                raise RevisionChanged("Ambiguous local evidence")
            revision = digest(["local-passage-2", item, row["version"], row["chunks"]])
            self.items[item] = self.raw_items[item] = revision
            self.metadata[item] = dict(id=item, kind=kind, channel=row["channel"], version=row["version"])
            self.local[item] = row
            self.by_kind.setdefault(kind, set()).add(item)

    def _check(self):
        if self.stamp != stamp(self._support, self._root, self._sources, readings=self._enabled):
            raise InputsChanging("Search inputs changed")

    def documents(self, ids: Iterable[str], *, include_readings: bool = True) -> Iterator[dict]:
        keys = list(dict.fromkeys(ids))
        if not keys:
            return
        if not set(keys) <= self.items.keys():
            raise RevisionChanged("Unapproved source")
        self._check()
        if self.local:
            for key in keys:
                if key in self.local:
                    yield self.local[key]
                    self._check()
            keys = [key for key in keys if key not in self.local]
            if not keys:
                return
        with _reader(self._root) as service, closing(story_sources.readonly(self._root / "kristal.db")) as db:
            yield from self._documents(keys, service, db, include_readings)
        self._check()

    def _documents(self, keys, service, db, include_readings):
        generation = _files(self._support, self._root)
        identity = generation[1][0][:2]
        for offset in range(0, len(keys), BATCH):
            if offset and _files(self._support, self._root) != generation:
                self._check()
            batch = keys[offset:offset + BATCH]
            originals = _read(self._root, batch, service)
            generation = _files(self._support, self._root)
            if generation[1][0][:2] != identity or _current_guard(self._support, db, generation) != self._guard:
                raise RevisionChanged("Read permissions changed")
            for item in originals:
                key = item["item_id"]
                doc = _document(item, self.metadata[key], self.readings.get(key) if include_readings else None)
                # The caller may spend time building the previous document.
                # Never release the next one under an approval that changed meanwhile.
                live = _files(self._support, self._root)
                if live != generation or doc["reading"] is not None:
                    self._check()
                    generation = live
                yield doc


@contextmanager
def _reader(root):
    """Reuse one local SDK runtime across the batches of a single authorized read."""
    from loguru import logger

    try:
        logger.remove(0)  # The default stderr handler prints private SDK diagnostics.
    except ValueError:
        pass
    settings = _LocalSettings(_env_file=None, data_dir=root, storage="sqlite", pipeline="off",
                              db_auto_schema=False, llm_provider="mock", log_level="ERROR")
    with closing(build_infra(settings)) as infra:
        with _lease(root, write=True):
            runtime = build_runtime(settings, infra, settings.public_base_url.rstrip("/"))
        try:
            # Older local runtimes return person data unconditionally. The
            # projection needs only authorized payloads and native locations.
            read = runtime.services.items.get_many
            if "include_attributions" in signature(read).parameters:
                read = partial(read, include_attributions=False)
            yield read
        finally:
            runtime.stop()


def _read(root, keys, service):
    caller = Caller(APP, DOMAIN, USER, None, "aksk")
    request = ItemsGetRequest(item_ids=keys, access=Access(purpose="更新本机原件检索"))
    with _lease(root, write=True):
        result = service(caller, request)
    items = result["items"]
    if result["not_found"] or [item["item_id"] for item in items] != keys:
        raise RevisionChanged("Incomplete original read")
    if not result["complete"]:
        # Kristal marks the whole response incomplete when just one message
        # is withheld. Only the visible remainder of those sessions is usable.
        masked = sum(any(m.get("withheld") for m in item["payload"].get("messages", ())) for item in items)
        if not masked or masked != sum(group["count"] for group in result["withheld"]):
            raise RevisionChanged("Unexpected partial original read")
    return items


def _passages(item):
    payload = item["payload"]
    if item["kind"] == "conversation":
        for message in payload["messages"]:
            content = message.get("content", ())
            role = message.get("role")
            if (role not in ("user", "assistant") or message.get("withheld")
                    or any(block.get("withheld") for block in content)):
                continue
            # Preserve the established trimmed windows and vector coordinates.
            # Only the citation origin moves back into the untrimmed message.
            if len(content) == 1 and content[0].get("type") == "text":
                source = content[0].get("text") or content[0].get("description") or ""
            else:
                source = "\n".join(b.get("text") or b.get("description") or ""
                                   for b in content if b.get("type") == "text")
            text = source.strip()
            if not story_sources._AGENT_WRAPPER.match(text):
                yield text, role, message.get("id"), message.get("at"), len(source) - len(source.lstrip())
        return
    if item["metadata"]["channel"] == "browser" and item["metadata"]["kind"] == "conversation":
        if any(b.get("withheld") for b in payload.get("content", [])):
            return
        turns = web_turns(payload)
        if turns:
            for turn in turns:
                if turn.get("role") in ("user", "assistant") and not turn.get("withheld"):
                    yield turn["text"], turn["role"], None, None, 0
            return
    text = "".join(block["text"] for block in payload.get("content", [])
                   if block["type"] == "text" and not block.get("withheld"))
    yield text, None, None, None, 0


def _chunks(item):
    head, tail = [], deque(maxlen=CHUNKS // 2)
    for text, role, message, at, base in _passages(item):
        for offset in range(0, len(text), CHARS):
            value = text[offset:offset + CHARS]
            if value.strip():
                target = head if len(head) < CHUNKS // 2 else tail
                target.append(dict(text=value, role=role, message=message, at=at, offset=base + offset))
    return head + list(tail)


def _document(item, expected, reading):
    meta = item["metadata"]
    if (
        item["owner_app_id"] != APP or item["visibility"] not in ("app", "domain")
        or item.get("withheld") or item["external_id"] != external_key(expected["id"])
        or item["version"] != expected["version"] or item["subtype"] != expected["subtype"]
        or ("source" in expected and meta.get("source") != expected["source"])
        or any(meta[k] != expected[k] for k in ("id", "kind", "channel"))
    ):
        raise RevisionChanged("Original changed after selection")
    return dict(expected, item=item["item_id"], title=item["payload"].get("title", ""),
                source=meta.get("source", ""), note=meta.get("note", ""), tags=meta.get("tags", []),
                created=meta["created"], updated=meta["updated"], chunks=_chunks(item), reading=reading)
