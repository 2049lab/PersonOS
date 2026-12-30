"""Disposable SQLite vector pages for exact search.

The database applies the authorization and time predicates on every load. SQLite's
data_version covers other connections. Temporary triggers cover this connection,
including other repositories using it. A rollback merely causes another read.
"""

from __future__ import annotations

import base64
import heapq
import struct
from collections import OrderedDict
from dataclasses import dataclass, field
from itertools import chain, groupby
from operator import itemgetter
from typing import AbstractSet, Any, Callable, Iterable, Iterator

from kristal.infrastructure.clients.sqlite import SQLite

_PAGE_ROWS = 1024  # [initial] group nearby rowids for copy-on-write updates
_MAX_BYTES = 512 << 20  # [initial] decoded payload plus estimated key overhead per connection
_KEY_BYTES = 256  # [initial] estimated key overhead per row
_MAX_SCOPES = 16  # [initial] also bounds empty and narrow searches
_MAX_DIRTY = 4096  # [initial] a bulk rewrite is cheaper to reload than to track individually

Scope = tuple[str, str, str, tuple[str, ...], tuple[str, ...]]
Row = dict[str, Any]
Key = tuple[int, str, int]
Load = Callable[[set[str] | None, int | None], Iterable[Row]]


def numpy_backend() -> Any:
    """Resolve the optional scorer lazily for both preloading and regular reads."""
    try:
        import numpy
    except ImportError:
        return None
    return numpy


@dataclass(frozen=True)
class Page:
    """One immutable float32 buffer. Readers can score it after releasing the DB lock."""

    keys: tuple[Key, ...]
    data: bytes
    memories: frozenset[str]

    starts: tuple[int, ...] = field(init=False)

    @classmethod
    def assemble(cls, entries: list[tuple[Key, bytes]]) -> Page:
        keys, vectors = zip(*sorted(entries), strict=True)
        if any(len(v) != len(vectors[0]) for v in vectors):
            raise ValueError("Vector dimension mismatch")
        return cls(keys, b"".join(vectors), frozenset(k[1] for k in keys))

    def __post_init__(self) -> None:
        starts = tuple(i for i, key in enumerate(self.keys) if not i or key[1] != self.keys[i - 1][1])
        object.__setattr__(self, "starts", starts)

    def ranked(self, query: list[float], *, allowed: AbstractSet[str], limit: int) -> Iterator[tuple[str, int, float]]:
        """Shortlist only distinct, eligible winners. Preserve scan order across equal scores."""
        width = len(query)
        if not width or len(self.data) != 4 * width * len(self.keys):
            raise ValueError("Vector dimension mismatch")
        if allowed.isdisjoint(self.memories):
            return
        np = numpy_backend()
        if np is None:
            vectors = struct.iter_unpack(f"<{width}f", self.data)
            for (_, mid, chunk), vector in zip(self.keys, vectors, strict=True):
                if mid in allowed:
                    yield mid, chunk, sum(a * b for a, b in zip(query, vector, strict=True))
            return
        matrix = np.frombuffer(self.data, dtype="<f4").reshape(-1, width)
        target = np.asarray(query, dtype="<f4")
        if not self.memories <= allowed:
            # A shared owner page can contain rows outside a narrower request.
            indices = [i for i, (_, mid, _) in enumerate(self.keys) if mid in allowed]
            scores = matrix[indices] @ target
            for i, score in zip(indices, scores.tolist(), strict=True):
                _, mid, chunk = self.keys[i]
                yield mid, chunk, score
            return
        scores = matrix @ target
        shortlist = 0 < limit < len(self.starts) == len(self.memories)
        dense = len(self.starts) * 4 <= len(self.keys)
        if (shortlist or dense) and np.isfinite(scores).all():
            positions = np.arange(len(scores))
            if len(self.starts) < len(scores):
                starts = np.asarray(self.starts)
                maxima = np.maximum.reduceat(scores, starts)
                lengths = np.diff(starts, append=len(scores))
                winners = np.where(scores == np.repeat(maxima, lengths), positions, len(scores))
                positions = np.minimum.reduceat(winners, starts)
                scores = maxima
            if shortlist:
                cutoff = np.partition(scores, -limit)[-limit]
                keep = scores > cutoff
                ties = np.flatnonzero(scores == cutoff)[:limit - np.count_nonzero(keep)]
                keep[ties] = True
                positions, scores = positions[keep], scores[keep]
            for i, score in zip(positions.tolist(), scores.tolist(), strict=True):
                _, mid, chunk = self.keys[i]
                yield mid, chunk, score
        else:
            for (_, mid, chunk), score in zip(self.keys, scores.tolist(), strict=True):
                yield mid, chunk, score

    def retained(self, dirty: set[str]) -> Iterable[tuple[Key, bytes]]:
        width = len(self.data) // len(self.keys)
        for i, key in enumerate(self.keys):
            if key[1] not in dirty:
                yield key, self.data[i * width:(i + 1) * width]


@dataclass
class _Snapshot:
    pages: dict[int, Page] = field(default_factory=dict)
    dirty: set[str] = field(default_factory=set)
    size: int = 0
    resume: int | None = None

    def refreshed(self, load: Load) -> Iterator[Page]:
        """Merge changes in rowid order. Reuse unchanged pages and stream any uncached suffix."""
        yield from _pages(load(self.dirty, self.resume), self.pages, self.dirty)
        if self.resume is not None:
            yield from _pages(load(None, self.resume))


def _pages(rows: Iterable[Row], previous: dict[int, Page] | None = None,
           dirty: set[str] | None = None) -> Iterator[Page]:
    """Group ordered rows, with a marker for each old page so deletions are visited too."""
    blocks = ((row["ordinal"] // _PAGE_ROWS, row) for row in rows)
    if previous:
        blocks = heapq.merge(blocks, ((n, None) for n in previous), key=itemgetter(0))
    for number, group in groupby(blocks, itemgetter(0)):
        entries = [((r["ordinal"], r["memory_id"], int(r["chunk"])), base64.b64decode(r["vector"]))
                   for _, r in group if r is not None]
        old = previous.get(number) if previous else None
        if old is not None and dirty:
            if not entries and old.memories.isdisjoint(dirty):
                yield old
                continue
            entries.extend(old.retained(dirty))
        if entries:
            yield Page.assemble(entries)


class VectorCache:
    """One per SQLite connection, used only under SQLite.cached_read."""

    def __init__(self, db: SQLite):
        self._snapshots: OrderedDict[Scope, _Snapshot] = OrderedDict()
        self._version: int | None = None
        db.conn.create_function("mark_vector_dirty", 4, self._mark)
        for action, refs in (("INSERT", ("NEW",)), ("UPDATE", ("OLD", "NEW")), ("DELETE", ("OLD",))):
            body = " ".join(f"SELECT mark_vector_dirty({r}.account_domain, {r}.user_id, "
                            f"{r}.memory_type, {r}.memory_id);" for r in refs)
            db.conn.execute(f"CREATE TEMP TRIGGER IF NOT EXISTS dirty_vectors_{action} "
                            f"AFTER {action} ON main.{db.table('vectors')} BEGIN {body} END")

    def _mark(self, domain: str, user: str, memory_type: str, memory: str) -> None:
        for scope, snapshot in list(self._snapshots.items()):
            if scope[:3] == (domain, user, memory_type):
                snapshot.dirty.add(memory)
                if len(snapshot.dirty) > _MAX_DIRTY:
                    del self._snapshots[scope]

    def warm(self, db: SQLite, scope: Scope, load: Load, rows: int, dim: int) -> bool:
        """Skip a known oversized publication before streaming any of its vectors."""
        if rows <= 0 or dim <= 0 or rows * (_KEY_BYTES + 4 * dim) > _MAX_BYTES:
            return False
        pages, overflow = self.read(db, scope, load)
        return overflow is None and sum(len(p.keys) for p in pages) == rows

    def read(self, db: SQLite, scope: Scope, load: Load) -> tuple[tuple[Page, ...], Iterator[Page] | None]:
        """Only immutable retained pages may leave the read transaction. Consume overflow inside it."""
        version = db.conn.execute("PRAGMA main.data_version").fetchone()[0]
        if version != self._version:
            self._snapshots.clear()
            self._version = version
        old = self._snapshots.pop(scope, None)
        if old is not None and not old.dirty:
            self._snapshots[scope] = old
            overflow = _pages(load(None, old.resume)) if old.resume is not None else None
            return tuple(old.pages.values()), overflow

        snapshot = _Snapshot()
        pages = old.refreshed(load) if old is not None else _pages(load(None, None))
        remaining = _MAX_BYTES - sum(s.size for s in self._snapshots.values())
        overflow = None
        for page in pages:
            number = page.keys[0][0] // _PAGE_ROWS
            size = len(page.data) + _KEY_BYTES * len(page.keys)
            if snapshot.size + size > _MAX_BYTES:
                snapshot.resume = number * _PAGE_ROWS
                overflow = chain((page,), pages)
                break
            snapshot.pages[number] = page
            snapshot.size += size
            while snapshot.size > remaining:
                remaining += self._snapshots.popitem(last=False)[1].size
        self._snapshots[scope] = snapshot
        if len(self._snapshots) > _MAX_SCOPES:
            self._snapshots.popitem(last=False)
        return tuple(snapshot.pages.values()), overflow
