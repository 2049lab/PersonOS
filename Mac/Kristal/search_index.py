"""Keep one resumable Kristal index per owner. See docs/shared-retrieval.md."""
from __future__ import annotations

import fcntl
import os
import re
import unicodedata
from datetime import datetime, timezone
from inspect import signature
from itertools import chain
from pathlib import Path
from typing import NamedTuple

import search_sources
from local_embeddings import LocalEmbeddings
from local_passages import LiteralMemory, raw_matches
from retrieval import CITATION_LIMIT, ReadingIndex, parts


FORMAT = "passages-v2"
WINDOW = 480
OVERLAP = 48
LEGACY_BATCH = 8
BATCH = 2048
MAX_WINDOWS = 1024
IMMEDIATE_WINDOWS = 24


class _Original(NamedTuple):
    row: dict
    locators: tuple[dict | int | None, ...]
    title: str
    title_count: int
    header: str = ""
    dialogue: bool = False

    def lexical(self):
        """Search the conversation and sender without embedding or citing them."""
        if not self.header:
            return self.row
        return dict(self.row, chunks=[self.header + text for text in self.row["chunks"]])

    def support(self, indices):
        """Count distinct native turns, never repeated windows of one message."""
        turns = {link["id"]: link["role"] for i in indices if isinstance(link := self.locators[i], dict)}
        if len(turns) < 2:
            return 0
        return min(len(turns), 3) - 1 + int(len(set(turns.values())) > 1)

    def evidence(self, index):
        """Compare complete bounded bodies or turns, never a shared heading or preview."""
        chunks = self.row["chunks"]
        locator = self.locators[index]
        if isinstance(locator, int):
            return None  # Local records have independent receipts.
        if locator:
            if self.dialogue:
                # A shared prompt may have different replies, even when the
                # replies omit the keyword. Never cite them just to compare.
                return tuple((link["role"], link["offset"], text)
                             for text, link in zip(chunks, self.locators) if link)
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
    header = doc["chunks"][0][:doc.get("header", 0)]
    return _Original(dict(item=doc["item"], version=doc["version"], chunks=chunks,
                          at=at, order=doc["item"]), tuple(positions), doc["title"], 0, header)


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
    locators = tuple(positions.values())
    dialogue = len({link["id"] for link in locators if link}) > 1
    return _Original(dict(item=doc["item"], version=doc["version"], chunks=list(positions),
                          at=at, order=doc["item"], title=title), locators, title, title_count, dialogue=dialogue)


def _cached(raw, keys):
    for key in keys:
        if key in raw and raw[key].row["chunks"]:
            yield raw[key].row


def raw_documents(view, keys, *, cache=None):
    """Stream original windows once. A prepared worker can also retain their locators."""
    keys = list(keys)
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
    if local:
        archive_keys = [key for key in keys if key not in local]
        archived = view.documents(archive_keys, include_readings=False) if archive_keys else ()
        rows = chain((local[key] for key in keys if key in local), archived)
    else:
        rows = view.documents(keys, include_readings=False)
    for doc in rows:
        original = _local_original(doc) if "locator" in doc else _original(doc)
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
        raise search_sources.InputsChanging("Index inputs changed")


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
        self._dialogues = set()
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

        def lexical(keys):
            for row in raw_documents(view, keys, cache=raw):
                yield raw[row["item"]].lexical()

        self.catalog.sync(view.readings, view.items, versions=versions, originals=originals or None,
                          load_originals=lexical)
        self._raw, self._fingerprints = raw, originals.copy()
        self._dialogues = {key for key, doc in raw.items() if doc.dialogue}
        self._prepared = (view.stamp, view.items.copy())

    def needs_sync(self, view):
        """Only the owner can modify the store. Each new preparation invalidates this check."""
        if not self._clean:
            self._clean = not self.memory.needs_sync(view.items)
        return not self._clean

    def source_match(self, doc, hit, index):
        original = self.original(hit)
        if not original or doc["version"] != hit.version:
            raise search_sources.RevisionChanged("Source changed after recall")
        chunk = original.locators[index]
        source = doc["locator"].copy()
        if doc["channel"] == "wechat":
            source["text"] = original.row["chunks"][index]
        else:
            source.update(doc["parts"][chunk])
        return source

    def has_discussions(self, scope):
        return not scope.keys().isdisjoint(self._dialogues)

    def discussions(self, scope, seen):
        """Narrow a hybrid supplement without traversing the media or message catalog."""
        return {key: scope[key] for key in self._dialogues if key in scope and key not in seen}

    def keyword_priority(self, query, item, found, strength):
        """Surface corroborating turns before a dated page can crowd them out."""
        original = self._raw.get(item)
        if not original or not original.dialogue:
            return 0
        if found is None:  # Reading part numbers never index raw windows.
            indices = (i for i, text in enumerate(original.row["chunks"])
                       if (loc := query.locate(text)) and loc[0] >= strength)
        else:
            indices = (i for i, loc in found.items() if loc[0] == strength)
        return original.support(indices)

    def raw_matches(self, query, scope, limit, rank=None):
        """Use only the same versioned raw windows the active reader was allowed to index."""
        # A reading changes the authorized item fingerprint, not the raw
        # fingerprint. Compare like with like before using the raw-only cache.
        if not self._prepared:
            return []
        revisions = self._prepared[1]
        keys = (k for k, revision in scope.items() if revisions.get(k) == revision)
        return raw_matches(query, (self._raw[k].lexical() for k in keys if k in self._raw), limit, rank)

    def original(self, hit):
        original = self._raw.get(hit.item)
        if original and original.row["version"] != hit.version:
            raise search_sources.RevisionChanged("Original changed after recall")
        return original

    def raw_match(self, hit, index=None, *, query=None, turns=None):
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
            if turns is not None:
                additional = turns
            for i in (index, *additional):
                if i != index and turns is None and query and not query.locate(row["chunks"][i]):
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
        self._dialogues.clear()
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
        # Older optional providers still require preparing a text inventory first.
        if "versions" not in signature(self.memory.sync_vectors).parameters:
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

        inventory = {}
        parameters = signature(self.memory.sync_vectors).parameters
        if lazy and "versions" in parameters:
            versions = {key: view.metadata[key]["version"] for key in view.items}
            inventory = dict(versions=versions, originals=view.raw_items, readings=set(view.readings))
        # A bounded window budget lets small messages share one publication
        # without putting whole conversations into a single encoding batch.
        batch_size = LEGACY_BATCH
        if "max_chunks" in parameters:
            inventory["max_chunks"] = MAX_WINDOWS
            batch_size = BATCH
        return self.memory.sync_vectors(
            view.items, lambda keys: documents(view, keys, originals=originals),
            load_originals=originals, reconcile=lambda: _check(reconcile),
            batch_size=batch_size, progress=progress, best_effort=best_effort, **inventory,
        )
