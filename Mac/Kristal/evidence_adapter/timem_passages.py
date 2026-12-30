"""External TiMem adapter for prepared evidence."""

from __future__ import annotations

import hashlib
import json
import re
import threading
from concurrent.futures import Executor
from contextlib import contextmanager
from dataclasses import dataclass, field, replace
from datetime import datetime
from pathlib import Path
from typing import TYPE_CHECKING, Any, Callable, Iterator, Mapping, Sequence
from uuid import uuid4

from kristal.domain.memory.external import ExternalChange, ExternalHit, ExternalMemoryModel, Ledger
from timem.passages import PassageIndex, Source

from .passage_sources import Documents, Views
from .passage_vectors import PassageVectors

if TYPE_CHECKING:
    from timem.evidence import EvidencePolicy
    from timem.retrieval import RetrievalPipeline


# A single local reader, never registered in a shared service. [initial]
_MAX_HITS = 20
_HANDLE = re.compile(r"\b[0-9a-f]{64}\b")


@dataclass(frozen=True)
class PassageHit:
    """Positions refer to the caller's current revision, not a cached display string."""

    item: str
    version: int
    segment: str
    part: int | None
    vector: dict[str, Any] | None
    parts: tuple[int, ...] = ()
    raw: bool = False
    span: tuple[int, int] | None = None
    copies: tuple[str, ...] = ()
    ranges: tuple[tuple[int, int, int], ...] = ()


@dataclass(frozen=True)
class _Update:
    views: Views
    handles: dict[str, str]
    text: dict[str, str]
    changed: dict[str, Source]


@dataclass(frozen=True)
class _Read:
    nonce: str
    term: str
    scope: dict[str, str]
    limit: int
    executor: Executor | None
    readings: bool
    exact: bool
    vectors: bool
    policy: EvidencePolicy | None
    pipeline: RetrievalPipeline | None
    trace: dict | None
    staged: dict[str, PassageHit] = field(default_factory=dict)


def _handle(item: str, revision: str, version: int) -> str:
    data = json.dumps([item, revision, version], separators=(",", ":")).encode()
    return hashlib.sha256(data).hexdigest()


class TiMemPassages(ExternalMemoryModel):
    """Bind TiMem sources to a single owner's external ledger in an embedded runtime."""

    memory_type = "timem_passages"
    sources = ("document/doc",)
    lens_enabled = False
    rewrite_replaces = True
    debounce_seconds = 0
    default_limit = _MAX_HITS
    search_timeout = 20.0  # [initial] allow a local encoder to start on first use

    def __init__(self, minimum: float, margin: float):
        super().__init__()
        self._index = PassageIndex()
        self._minimum, self._margin = minimum, margin
        self._lock = threading.RLock()
        self._namespace: str | None = None
        self._registered: dict[str, str] = {}
        self._segments: dict[str, list[str]] = {}
        self._linked = False
        self._pending: _Update | None = None
        self._keys: dict[str, str] = {}
        self._text: dict[str, str] = {}
        self._read: _Read | None = None
        self.views = Views.of({}, {}, {}, set())
        self.handles: dict[str, str] = {}
        self.backend: PassageVectors | None = None
        self.vectors = None

    def connect(self, directory: Path, embedder: Any, model_id: str, *, existing_only: bool = False) -> None:
        from timem.vectors import VectorCollection

        if self.backend is not None:
            raise RuntimeError("A vector directory is already attached")
        if existing_only and not (directory / "inputs.json").is_file():
            raise ValueError("Missing published vector revisions")
        backend = PassageVectors(directory / "index", embedder, model_id=model_id, existing_only=existing_only)
        try:
            self.vectors = VectorCollection(directory, backend)
            self._minimum = getattr(embedder, "minimum", self._minimum)
            self._margin = getattr(embedder, "margin", self._margin)
            self.backend = backend
        finally:
            if self.backend is None:
                backend.close()

    def _bind(self, namespace: str) -> None:
        if self._namespace is None:
            self._namespace = namespace
        if self._namespace != namespace:
            raise PermissionError("Unexpected passage namespace")

    def apply(self, namespace: str, changes: Sequence[ExternalChange], ledger: Ledger) -> dict[str, list[str]]:
        """Bind every handle to its ledger segment without duplicating its contents."""
        with self._lock:
            self._bind(namespace)
            self._linked = False
            batch = {}
            for change in changes:
                ids = _HANDLE.findall(change.new.text) if change.new else []
                if not ids:
                    raise ValueError("Missing passage references")
                segment = change.new.segment_id
                batch[change.ref] = [segment]
                self._segments[segment] = ids
                self._registered.update(dict.fromkeys(ids, segment))
            self._sync_if_complete()
            return batch

    def delete_ids(self, namespace: str, ids: Sequence[str]) -> bool:
        with self._lock:
            self._bind(namespace)
            self._linked = False
            for segment in ids:
                for token in self._segments.pop(segment, ()):
                    if self._registered.get(token) == segment:
                        del self._registered[token]
            self._sync_if_complete()
            return True

    def drop(self, namespace: str) -> None:
        with self._lock:
            self._bind(namespace)
            self._registered.clear()
            self._segments.clear()
            self._linked = False
            self._index.close()
            self._index = PassageIndex()
            self._keys.clear()
            self._text.clear()
            self.handles = {}
            self.views = Views.of({}, {}, {}, set())
            if self.backend and not self.backend.existing_only:
                self.vectors.sync({}, lambda keys: [], reconcile=lambda: None)

    def _sync_if_complete(self) -> None:
        """T4 may split one write into several changes. Index exactly once on the last one."""
        update = self._pending
        if (update is None or len(self._registered) != len(update.handles)
                or self._registered.keys() != set(update.handles.values())):
            return
        self._index.sync(update.text, update.changed.__getitem__)
        self.views = update.views
        self._text = update.text
        self.handles = update.handles
        self._keys = {token: key for key, token in self.handles.items()}
        self._pending = None

    @contextmanager
    def preparing(self, revisions: dict[str, str], versions: dict[str, int],
                  load: Callable[[str], Source | None], originals: dict[str, str],
                  load_originals: Documents | None) -> Iterator[dict[str, str]]:
        """Stage changed sources for the external write without putting evidence in task bodies."""
        handles = self.inventory(revisions, versions, originals)
        text, changed = {}, {}
        previous = self.views
        for key, token in handles.items():
            if token == self.handles.get(key):
                if key in previous.reviewed:
                    text[key] = revisions[key]
                continue
            if previous.revisions.get(key) == revisions[key] and previous.versions[key] != versions[key]:
                raise ValueError("A new source version requires a new revision")
            row = load(key)
            if row is not None:
                changed[key] = row
                text[key] = revisions[key]

        views = Views.of(revisions, versions, originals, set(text))
        views.raw_text(previous, self._text, load_originals, text, changed)
        with self._lock:
            self._pending = _Update(views, handles, text, changed) if handles != self.handles else None
        try:
            yield handles
            with self._lock:
                if self._pending or self._registered.keys() != self._keys.keys():
                    raise RuntimeError("Incomplete passage ledger")
                self._linked = True
        finally:
            with self._lock:
                self._pending = None

    def inventory(self, revisions: dict[str, str], versions: dict[str, int],
                  originals: dict[str, str]) -> dict[str, str]:
        Views.validate(revisions, versions)
        handles = {}
        previous = self.views
        for k, r in revisions.items():
            if (previous.revisions.get(k) == r and previous.versions[k] == versions[k]
                    and previous.originals.get(k) == originals.get(k)):
                handles[k] = self.handles[k]
                continue
            token = _handle(k, r, versions[k])
            handles[k] = _handle(token, originals[k], versions[k]) if k in originals else token
        return handles

    @contextmanager
    def reading(self, term: str, allowed: Mapping[str, str], limit: int, executor: Executor | None,
                readings: bool, exact: bool, vectors: bool,
                policy: EvidencePolicy | None, pipeline: RetrievalPipeline | None, trace: dict | None) -> Iterator[str]:
        """A one-use nonce crosses the SDK query boundary in place of the user's text."""
        revisions = self.views.revisions
        scope = revisions if type(allowed) is dict and allowed == revisions else {
            k: r for k, r in allowed.items() if k in revisions and revisions[k] == r
        }
        request = _Read(uuid4().hex, term, scope, min(limit, _MAX_HITS), executor,
                        readings, exact, vectors, policy, pipeline, {} if trace is not None else None)
        self._read = request
        try:
            yield request.nonce
        finally:
            self._read = None

    def search(self, namespace: str, query: str, limit: int, *,
               time_range: tuple[datetime | None, datetime | None] = (None, None)) -> list[ExternalHit]:
        with self._lock:
            req = self._read
            if not self._linked or not req or req.nonce != query or namespace != self._namespace or any(time_range):
                return []
            scope = req.scope
            views = self.views
            visible = views.visible(scope, req.readings)
            count = min(limit, req.limit)
            trace = {} if req.trace is not None else None
            hits = self._index.recall(req.term, allowed=visible, versions=views.indexed_versions,
                                      vectors=self.vectors if req.vectors else None,
                                      executor=req.executor, exact=req.exact,
                                      limit=count, groups=views.aliases,
                                      minimum=self._minimum, margin=self._margin,
                                      policy=req.policy, pipeline=req.pipeline, trace=trace)
            if self._read is not req:
                return []
            result = []
            for hit in hits:
                key = views.aliases.get(hit.item, hit.item)
                if hit.item not in visible or key not in scope:
                    continue
                token = self.handles[key]
                vector = None
                if hit.vector is not None:
                    if hit.vector.get("item") != hit.item or hit.vector.get("version") != views.versions[key]:
                        continue
                    vector = {k: hit.vector[k] for k in ("chunk", "score", "version")}
                # Keep identifiers and evidence positions private to this read. Only handles
                # and ledger segment IDs cross Kristal's serialization and tracing boundary.
                copies = dict.fromkeys(views.aliases.get(i, i) for i in hit.copies if i in visible)
                copies.pop(key, None)
                segment = self._registered[token]
                verified = tuple(k for k in copies if k in scope and self.handles[k] in self._registered)
                req.staged[token] = PassageHit(
                    key, views.versions[key], segment, hit.part, vector, parts=hit.parts,
                    raw=hit.item not in views.reviewed, span=hit.span, copies=verified, ranges=hit.ranges,
                )
                related = (self._registered[self.handles[k]] for k in verified)
                sources = tuple(dict.fromkeys((segment, *related)))
                result.append(ExternalHit(id=token, text=token, score=1 / len(req.staged),
                                          source_ids=sources))
                if len(result) == count:
                    break
            if trace is not None and len(req.staged) == len(hits):
                views.export_trace(trace, req.trace, visible)
            return result

    def resolve(self, package: dict[str, Any], trace: dict | None) -> list[PassageHit]:
        """The base class maps IDs to segments. Reject missing or ambiguous provenance."""
        req = self._read
        if not req or not package.get("complete"):
            return []
        segments = {s["segment_id"] for s in package["segments"]}
        linked = {}
        for section in package["sections"]:
            if section["memory_type"] != self.memory_type:
                continue
            for memory in section["memories"]:
                for hit in memory["data"]["hits"]:
                    linked[hit["id"]] = segments.intersection(hit["segments"])

        # Kristal authorizes the links. The ordered TiMem hits remain authoritative.
        output = []
        complete = True
        for token, source in req.staged.items():
            verified = linked.get(token)
            if not verified or source.segment not in verified or source.item not in req.scope:
                continue
            if self._registered.get(token) != source.segment or self._keys.get(token) != source.item:
                continue
            vector = dict(source.vector, item=source.item, segment=source.segment) if source.vector else None
            copies = tuple(k for k in source.copies if k in req.scope and
                           self._registered.get(self.handles[k]) in verified)
            complete = complete and copies == source.copies
            output.append(replace(source, vector=vector, copies=copies))
        # A timed-out or partially withheld context must never leave text in diagnostics.
        if trace is not None and req.trace is not None and complete and len(output) == len(req.staged):
            trace.update(req.trace)
        return output[:req.limit]

    def close(self) -> None:
        with self._lock:
            self._index.close()
            if self.backend:
                self.backend.close()
            self.backend = self.vectors = None
