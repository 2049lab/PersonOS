"""Keep one resumable Kristal index per owner. See docs/shared-retrieval.md."""
from __future__ import annotations

import fcntl
import os
from pathlib import Path

import search_sources
from local_embeddings import LocalEmbeddings
from retrieval import ReadingIndex, parts


FORMAT = "passages-v2"
WINDOW = 480
OVERLAP = 48
BATCH = 128


def windows(text):
    start = 0
    while start < len(text):
        end = start + WINDOW
        if part := text[start:end].strip():
            yield part
        if end >= len(text):
            return
        start = end - OVERLAP


def passages(row):
    # Indexing and hit resolution must assign exactly the same block number and citation.
    return [dict(part, text=text) for part in parts(row) for text in windows(part["text"])]


def documents(view, ids):
    for key in ids:
        if row := view.readings.get(key):
            yield dict(item=key, version=row["item_version"], chunks=[
                p["text"] for p in passages(row)
            ])
    for doc in view.documents(key for key in ids if key not in view.readings):
        title = doc["title"].strip()
        texts = [doc["note"].strip(), *(chunk["text"].strip() for chunk in doc["chunks"])]
        if title and not any(t.startswith(title) for t in texts):
            texts.insert(0, title)
        chunks = [part for text in texts for part in windows(text)]
        if chunks:
            yield dict(item=doc["item"], version=doc["version"], chunks=list(dict.fromkeys(chunks)))


class SharedIndex:
    """The app worker and scheduled producer serialize writes through the same private directory."""

    def __init__(self, support: Path, embedder=None, *, catalog=None):
        self.embedder = embedder or LocalEmbeddings(support)
        self.directory = support / "KristalRetrieval"
        self.catalog = catalog if catalog is not None else ReadingIndex()
        self.memory = self.catalog.memory
        self._prepared = None
        self._lock = None

    def prepare(self, view):
        """The caller owns text preparation. A delayed writer must never revert it."""
        if self._prepared == (view.stamp, view.items):
            return
        versions = {key: view.metadata[key]["version"] for key in view.items}
        # A failed refresh can unpublish the previous ledger. Retrying that
        # same snapshot must go back through Kristal before we serve it.
        self._prepared = None
        self.catalog.sync(view.readings, view.items, versions=versions)
        self._prepared = (view.stamp, view.items.copy())

    def acquire(self):
        if self.memory.connected:
            return True
        if not self.embedder.installed:
            return False
        path = self.directory
        path.mkdir(mode=0o700, exist_ok=True)
        if path.is_symlink() or path.stat().st_uid != os.getuid() or path.stat().st_mode & 0o077:
            raise PermissionError("Expected private retrieval directory")
        lease = os.fdopen(os.open(path / "owner.lock", os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600), "r+")
        try:
            try:
                fcntl.flock(lease, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                # Losing the vector lease must not close our prepared text.
                return False
            if any((path / name).is_symlink() for name in ("index", "inputs.json", "empty.json")):
                raise PermissionError("Unexpected retrieval path")
            self.memory.connect(path, self.embedder, model_id=f"{self.embedder.model_id}:{FORMAT}")
            self._lock = lease
            return True
        finally:
            if self._lock is not lease:
                lease.close()

    def close(self):
        try:
            self.catalog.close()
        finally:
            try:
                self.embedder.close()
            finally:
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

    def sync(self, view, *, reconcile=lambda: True, progress=None):
        """Synchronous entry point. Prepare on the calling thread before any vector work."""
        self.prepare(view)
        return self.sync_vectors(view, reconcile=reconcile, progress=progress)

    def sync_vectors(self, view, *, reconcile, progress=None):
        if not self.memory.connected:
            raise RuntimeError("Missing index lease")

        def check_snapshot():
            if not reconcile():
                raise search_sources.RevisionChanged("Index inputs changed")

        return self.memory.sync_vectors(
            view.items, lambda keys: documents(view, keys), reconcile=check_snapshot,
            batch_size=BATCH, progress=progress,
        )
