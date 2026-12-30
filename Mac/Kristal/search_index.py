"""Keep one resumable Kristal index per owner. See docs/shared-retrieval.md."""
from __future__ import annotations

import fcntl
import os
from datetime import datetime, timezone
from pathlib import Path
from typing import NamedTuple

import search_sources
from embedding_install import report_index
from local_embeddings import LocalEmbeddings
from retrieval import CITATION_LIMIT, ReadingIndex, parts


FORMAT = "passages-v2"
WINDOW = 480
OVERLAP = 48
BATCH = 2048
MAX_WINDOWS = 1024
IMMEDIATE_WINDOWS = 24


class _Original(NamedTuple):
    row: dict
    locators: tuple[dict | int | None, ...]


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


def _local_original(doc):
    """Use the same windows for ranking and for resolving a frame or message."""
    chunks, positions = [], []
    for index, text in enumerate(doc["chunks"]):
        if doc["channel"] == "wechat":
            text = text[doc["header"]:]
        for part in windows(text):
            chunks.append(part)
            positions.append(index)
    at = datetime.fromtimestamp(doc["locator"].get("sent", 0) / 1000, timezone.utc)
    return _Original(dict(item=doc["item"], version=doc["version"], chunks=chunks,
                          at=at, order=doc["item"]), tuple(positions))


def _original(doc):
    """Retain the existing vector window order and attach exact offsets for raw hits."""
    chunks = [(doc["note"], None), *((c["text"], c) for c in doc["chunks"])]
    title = doc["title"].strip()
    if title and not any(text.strip().startswith(title) for text, _ in chunks):
        chunks.insert(0, (title, None))
    positions = {}
    for text, origin in chunks:
        base = len(text) - len(text.lstrip())
        for start, part in _spans(text.strip()):
            citation = None
            if origin and origin.get("message") and origin.get("at") and origin.get("role"):
                citation = dict(id=origin["message"], at=origin["at"], role=origin["role"],
                                offset=origin["offset"] + base + start, length=len(part))
            if part not in positions or not positions[part]:
                positions[part] = citation
    at = datetime.fromtimestamp(doc.get("updated") or doc.get("created") or 0, timezone.utc)
    return _Original(dict(item=doc["item"], version=doc["version"], chunks=list(positions),
                          at=at, order=doc["item"]), tuple(positions.values()))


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
    # Messages and media are already part of this snapshot. The writer
    # reconciles before publication and the reader before serving any hits.
    local = getattr(view, "local", {})
    if local and all(key in local for key in keys):
        rows = (local[key] for key in keys)
    else:
        rows = view.documents(keys, include_readings=False)
    for doc in rows:
        original = _local_original(doc) if "locator" in doc else _original(doc)
        if cache is not None:
            cache[doc["item"]] = original
        if original.row["chunks"]:
            yield original.row


def _text_originals(view, keys, cache):
    # Preserve the exact same window ordinals. A conversation title or sender
    # is a lexical cue, not part of the message we embed or cite.
    local = getattr(view, "local", {})
    for row in raw_documents(view, keys, cache=cache):
        doc = local.get(row["item"])
        if doc and doc["channel"] == "wechat":
            header = doc["chunks"][0][:doc["header"]]
            yield dict(row, chunks=[header + part for part in row["chunks"]])
        else:
            yield row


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


def _check(reconcile, staged):
    if not reconcile(staged):
        raise search_sources.RevisionChanged("Index inputs changed")


class SharedIndex:
    """The app worker and scheduled producer serialize writes through the same private directory."""

    def __init__(self, support: Path, embedder=None, *, catalog=None):
        self.embedder = embedder or LocalEmbeddings(support)
        self.directory = support / "KristalRetrieval"
        self.catalog = catalog if catalog is not None else ReadingIndex()
        self.memory = self.catalog.memory
        self._prepared = None
        self._clean = False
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
        self._clean = False
        self.catalog.sync(view.readings, view.items, versions=versions, originals=originals or None,
                          load_originals=lambda keys: _text_originals(view, keys, raw))
        self._raw, self._fingerprints = raw, originals.copy()
        self._prepared = (view.stamp, view.items.copy())

    def needs_sync(self, view):
        """Only the owner can modify the store. Each new preparation invalidates this check."""
        if not self._clean:
            self._clean = not self.memory.needs_sync(view.items)
        return not self._clean

    def source_match(self, doc, hit):
        row, positions = self._raw[hit.item]
        if row["version"] != hit.version or doc["version"] != hit.version:
            raise search_sources.RevisionChanged("Source changed after recall")
        index = hit.part if hit.part is not None else hit.vector["chunk"]
        chunk = positions[index]
        source = doc["locator"].copy()
        if doc["channel"] == "wechat":
            source["text"] = row["chunks"][index]
        else:
            source.update(doc["parts"][chunk])
        return source

    def raw_match(self, hit):
        row, locators = self._raw[hit.item]
        if row["version"] != hit.version:
            raise search_sources.RevisionChanged("Original changed after recall")
        index = hit.part if hit.part is not None else hit.vector["chunk"]
        text = row["chunks"][index]
        links = []
        if locators[index] is not None:
            for i in (index, *hit.parts):
                locator = locators[i]
                if locator and not any(c["id"] == locator["id"] for c in links):
                    links.append(locator)
                if len(links) >= CITATION_LIMIT:
                    break
        return text, links

    def acquire(self, *, scheduled=False, existing_only=False):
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

    @property
    def prepared(self):
        return self._prepared is not None

    def _disconnect(self):
        # The backend has its own SQLite lease. Drop it before releasing the
        # directory to another process, including on a failed shutdown.
        self._prepared, self._clean = None, False
        try:
            self.catalog.close()
        finally:
            if self._waiting:
                self._waiting.close()
                self._waiting = None
            if self._lock:
                self._lock.close()
                self._lock = None

    def release_idle(self):
        """Keep reusable raw windows and the encoder, never a detached vector cache."""
        if self._lock:
            self._disconnect()
            self.catalog = ReadingIndex()
            self.memory = self.catalog.memory
        elif self._waiting:
            self._waiting.close()
            self._waiting = None

    def close(self):
        self._raw, self._fingerprints = {}, {}
        try:
            self._disconnect()
        finally:
            self.embedder.close()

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
        return self.sync_vectors(view, reconcile=lambda _: reconcile(), progress=progress)

    def prune(self, view, *, reconcile):
        self.memory.prune(view.items, originals=view.raw_items, readings=set(view.readings),
                          reconcile=lambda: _check(reconcile, view.readings))

    def scheduled(self, view, *, reconcile):
        """A dedicated writer never searches. Materialize only changed original windows."""
        if not self.embedder.installed:
            self.prune(view, reconcile=reconcile)
            return
        self.sync_vectors(view, reconcile=reconcile, lazy=True)

    def sync_vectors(self, view, *, reconcile, progress=None, best_effort=False, lazy=False):
        if not self.memory.connected:
            raise RuntimeError("Missing index lease")

        raw = self._raw
        staged = set()

        def originals(keys):
            return raw_documents(view, keys) if lazy else _cached(raw, keys)

        def load(keys):
            staged.update(k for k in keys if k in view.readings)
            return documents(view, keys, originals=originals)

        def published(done, total):
            # TiMem can load multiple small documents before splitting them by
            # window budget. Keep uncommitted L2s covered by the next check.
            ready, skipped = self.ready, self.skipped
            staged.difference_update({key for key in staged
                                      if view.items[key] in (ready.get(key), skipped.get(key))})
            report_index(self.directory, done, total)
            if progress:
                progress(done, total)

        inventory = {}
        if lazy:
            versions = {key: view.metadata[key]["version"] for key in view.items}
            inventory = dict(versions=versions, originals=view.raw_items, readings=set(view.readings))
        # A bounded window budget lets small messages share one publication
        # without putting whole conversations into a single encoding batch.
        return self.memory.sync_vectors(
            view.items, load, load_originals=originals, reconcile=lambda: _check(reconcile, staged),
            batch_size=BATCH, max_chunks=MAX_WINDOWS, progress=published, best_effort=best_effort, **inventory,
        )
