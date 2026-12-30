"""Keep one resumable Kristal index per owner. See docs/shared-retrieval.md."""
from __future__ import annotations

import fcntl
import os
import re
import unicodedata
from datetime import datetime, timezone
from pathlib import Path
from typing import NamedTuple

import search_sources
from local_embeddings import LocalEmbeddings
from local_passages import LiteralMemory
from retrieval import CITATION_LIMIT, ReadingIndex, parts


FORMAT = "passages-v2"
WINDOW = 480
OVERLAP = 48
BATCH = 8
IMMEDIATE_WINDOWS = 24


class _Original(NamedTuple):
    row: dict
    locators: tuple[dict | None, ...]
    title: str
    title_count: int

    def evidence(self, index):
        """Compare complete bounded bodies or turns, never a shared heading or preview."""
        chunks = self.row["chunks"]
        locator = self.locators[index]
        if locator:
            texts = [text for text, link in zip(chunks, self.locators)
                     if link and link["id"] == locator["id"]]
        else:
            texts = chunks[self.title_count:]
        return evidence_key(texts)


def evidence_key(texts):
    # Keep punctuation, amounts, case and word boundaries. A copied line can gain
    # spaces at either side of Han characters when moving between text formats.
    result = []
    for text in texts:
        value = " ".join(unicodedata.normalize("NFC", text).split())
        if " " in value:
            value = re.sub(r"(?<=[\u3400-\u9fff]) | (?=[\u3400-\u9fff])", "", value)
        result.append(value)
    return tuple(result) if sum(map(len, result)) >= 8 else None


def _spans(text):
    start = 0
    while start < len(text):
        end = start + WINDOW
        section = text[start:end]
        if part := section.strip():
            yield start + len(section) - len(section.lstrip()), part
        if end >= len(text):
            return
        start = end - OVERLAP


def windows(text):
    for _, part in _spans(text):
        yield part


def passages(row):
    # Indexing and hit resolution must assign exactly the same block number and citation.
    return [dict(part, text=text) for part in parts(row) for text in windows(part["text"])]


def _original(doc):
    """Retain the existing vector window order and attach exact offsets for raw hits."""
    chunks = [(doc["note"], None), *((c["text"], c) for c in doc["chunks"])]
    title = doc["title"].strip()
    title_only = bool(title) and not any(text.strip().startswith(title) for text, _ in chunks)
    if title_only:
        chunks.insert(0, (title, None))
    positions = {}
    title_count = 0
    for pos, (text, origin) in enumerate(chunks):
        base = len(text) - len(text.lstrip())
        for start, part in _spans(text.strip()):
            citation = None
            if origin and origin.get("message") and origin.get("at") and origin.get("role"):
                citation = dict(id=origin["message"], at=origin["at"], role=origin["role"],
                                offset=origin["offset"] + base + start, length=len(part))
            if part not in positions or not positions[part]:
                positions[part] = citation
        if pos == 0 and title_only:
            title_count = len(positions)
    at = datetime.fromtimestamp(doc.get("updated") or doc.get("created") or 0, timezone.utc)
    return _Original(dict(item=doc["item"], version=doc["version"], chunks=list(positions),
                          at=at, order=doc["item"], title=title), tuple(positions.values()), title, title_count)


def _cached(raw, keys):
    for key in keys:
        if key in raw and raw[key].row["chunks"]:
            yield raw[key].row


def raw_documents(view, keys, *, cache=None):
    """Stream original windows once. A prepared worker can also retain their locators."""
    if cache:
        # Acquiring or losing an L2 changes the internal location of raw text
        # but need not read its unchanged original again.
        yield from _cached(cache, keys)
        keys = [k for k in keys if k not in cache]
    if not keys:
        return
    for doc in view.documents(keys, include_readings=False):
        original = _original(doc)
        if cache is not None:
            cache[doc["item"]] = original
        if original.row["chunks"]:
            yield original.row


def documents(view, ids, *, originals=None):
    for key in ids:
        if row := view.readings.get(key):
            yield dict(item=key, version=row["item_version"], chunks=[
                p["text"] for p in passages(row)
            ])
    raw = [key for key in ids if key not in view.readings]
    if raw:
        yield from raw_documents(view, raw) if originals is None else originals(raw)


def _lockfile(path):
    flags = os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW
    return os.fdopen(os.open(path, flags, 0o600), "r+")


def _check(reconcile):
    if not reconcile():
        raise search_sources.RevisionChanged("Index inputs changed")


class SharedIndex:
    """The app worker and scheduled producer serialize writes through the same private directory."""

    def __init__(self, support: Path, embedder=None, *, catalog=None):
        self.embedder = embedder or LocalEmbeddings(support)
        self.directory = support / "KristalRetrieval"
        self.catalog = catalog if catalog is not None else ReadingIndex()
        self.memory = self.catalog.memory
        self._prepared = None
        self._raw = {}
        self._fingerprints = {}
        self._lock = None
        self._waiting = None

    def prepare(self, view):
        """The caller owns text preparation. A delayed writer must never revert it."""
        if self._prepared == (view.stamp, view.items):
            return
        versions = {key: view.metadata[key]["version"] for key in view.items}
        originals = getattr(view, "raw_items", None)
        if originals is None:
            originals = {k: v for k, v in view.items.items() if k not in view.readings}
        # A writer can still be using the previous mapping. Swap at publication
        # and share only immutable windows whose raw source is still authorized.
        raw = {k: self._raw[k] for k, revision in originals.items()
               if self._fingerprints.get(k) == revision and k in self._raw}
        # A failed refresh can unpublish the previous ledger. Retrying that
        # same snapshot must go back through Kristal before we serve it.
        self._prepared = None
        self.catalog.sync(view.readings, view.items, versions=versions, originals=originals or None,
                          load_originals=lambda keys: raw_documents(view, keys, cache=raw))
        self._raw, self._fingerprints = raw, originals.copy()
        self._prepared = (view.stamp, view.items.copy())

    def question_matches(self, query, scope, limit):
        """Use only the same versioned raw windows the active reader was allowed to index."""
        # A reading changes the authorized item fingerprint, not the raw
        # fingerprint. Compare like with like before using the raw-only cache.
        if not self._prepared:
            return []
        revisions = self._prepared[1]
        allowed = {k: v for k, v in scope.items() if revisions.get(k) == v and k in self._raw}
        if not allowed:
            return []
        versions = {k: self._raw[k].row["version"] for k in allowed}
        reader = LiteralMemory()
        reader.prepare(allowed, versions, lambda _: None, originals=allowed,
                       load_originals=lambda keys: _cached(self._raw, keys))
        return reader.context(query.term, allowed=allowed, limit=limit, readings=False, query=query)

    def original(self, hit):
        original = self._raw.get(hit.item)
        if original and original.row["version"] != hit.version:
            raise search_sources.RevisionChanged("Original changed after recall")
        return original

    def raw_match(self, hit, index=None, *, query=None):
        original = self.original(hit)
        if not original:
            raise search_sources.RevisionChanged("Missing original after recall")
        row, locators = original.row, original.locators
        if index is None:
            index = hit.part if hit.part is not None else hit.vector["chunk"]
        text = row["chunks"][index]
        links = []
        if locators[index] is not None:
            additional = hit.parts if hit.raw else ()
            if query and query.question and not query.question.multiple:
                # Secondary candidates can include another edition of this fact.
                additional = ()
            for i in (index, *additional):
                if i != index and query and not query.locate(row["chunks"][i]):
                    continue
                locator = locators[i]
                if locator and not any(c["id"] == locator["id"] for c in links):
                    links.append(locator)
                if len(links) >= CITATION_LIMIT:
                    break
        return text, links

    def acquire(self, *, scheduled=False, existing_only=False):
        if isinstance(self.memory, LiteralMemory):
            return False
        if self.memory.connected:
            return True
        path = self.directory
        # A removed model prevents inference, never withdrawal from a previous index.
        installed = self.embedder.installed
        if existing_only and not installed:
            return False
        if (existing_only or not installed) and not (path / "index/kristal.db").is_file():
            return False
        if not existing_only:
            path.mkdir(mode=0o700, exist_ok=True)
        if path.is_symlink() or path.stat().st_uid != os.getuid() or path.stat().st_mode & 0o077:
            raise PermissionError("Expected private retrieval directory")
        lease = _lockfile(path / "owner.lock")
        try:
            try:
                fcntl.flock(lease, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                if not scheduled and not existing_only and self._waiting is None:
                    marker = _lockfile(path / "interactive.lock")
                    try:
                        fcntl.flock(marker, fcntl.LOCK_SH | fcntl.LOCK_NB)
                        self._waiting = marker
                    finally:
                        if self._waiting is None:
                            marker.close()
                return False
            if self._waiting:
                self._waiting.close()
                self._waiting = None
            if any((path / name).is_symlink() for name in ("index", "inputs.json", "empty.json")):
                raise PermissionError("Unexpected retrieval path")
            self.memory.connect(path, self.embedder, model_id=f"{self.embedder.model_id}:{FORMAT}",
                                existing_only=existing_only)
            self._lock = lease
            return True
        finally:
            if self._lock is not lease:
                lease.close()

    def requested(self):
        """The scheduled writer yields after a committed batch if a reader is waiting."""
        with _lockfile(self.directory / "interactive.lock") as marker:
            try:
                fcntl.flock(marker, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                return True
        return False

    @property
    def waiting(self):
        return self._waiting is not None

    def close(self):
        self._raw, self._fingerprints, self._prepared = {}, {}, None
        try:
            self.catalog.close()
        finally:
            try:
                self.embedder.close()
            finally:
                if self._waiting:
                    self._waiting.close()
                    self._waiting = None
                if self._lock:
                    self._lock.close()
                    self._lock = None

    @property
    def ready(self):
        return self.memory.ready

    @property
    def skipped(self):
        return self.memory.skipped

    def changes(self, view):
        return self.memory.changes(view.items)

    def small_update(self, changed):
        return sum(len(self._raw[k].row["chunks"]) for k in changed if k in self._raw) <= IMMEDIATE_WINDOWS

    def sync(self, view, *, reconcile=lambda: True, progress=None):
        """Synchronous entry point. Prepare on the calling thread before any vector work."""
        self.prepare(view)
        return self.sync_vectors(view, reconcile=reconcile, progress=progress)

    def prune(self, view, *, reconcile):
        self.memory.prune(view.items, originals=view.raw_items, readings=set(view.readings),
                          reconcile=lambda: _check(reconcile))

    def scheduled(self, view, *, reconcile):
        """A dedicated writer never searches. Materialize only changed original windows."""
        if not self.embedder.installed:
            self.prune(view, reconcile=reconcile)
            return
        versions = {key: view.metadata[key]["version"] for key in view.items}
        self.catalog.sync(view.readings, view.items, versions=versions, originals=view.raw_items,
                          load_originals=lambda keys: ())
        self.sync_vectors(view, reconcile=reconcile, lazy=True)

    def sync_vectors(self, view, *, reconcile, progress=None, best_effort=False, lazy=False):
        if not self.memory.connected:
            raise RuntimeError("Missing index lease")

        raw = self._raw

        def originals(keys):
            return raw_documents(view, keys) if lazy else _cached(raw, keys)

        return self.memory.sync_vectors(
            view.items, lambda keys: documents(view, keys, originals=originals),
            load_originals=originals, reconcile=lambda: _check(reconcile),
            batch_size=BATCH, progress=progress, best_effort=best_effort,
        )
